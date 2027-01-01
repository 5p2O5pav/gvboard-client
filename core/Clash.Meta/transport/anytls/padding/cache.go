package padding

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"sync"
	"time"
)

const cacheFileVersion = 1

type cacheEntry struct {
	Scheme    string `json:"scheme"`
	MD5       string `json:"md5"`
	UpdatedAt int64  `json:"updated_at"`
}

type cacheFile struct {
	Version int                   `json:"version"`
	Schemes map[string]cacheEntry `json:"schemes"`
}

var cacheMu sync.Mutex

// CacheKey returns a stable, non-reversible key for one AnyTLS server/account
// pair so that padding schemes are shared across profiles and proxy names.
func CacheKey(server string, passwordSha256 []byte) string {
	h := sha256.New()
	_, _ = h.Write([]byte(server))
	_, _ = h.Write([]byte{0})
	_, _ = h.Write(passwordSha256)
	return hex.EncodeToString(h.Sum(nil))
}

// LoadCachedScheme returns the cached raw padding scheme for key, or nil when
// the file, key, or scheme is missing or invalid.
func LoadCachedScheme(cachePath, key string) []byte {
	if cachePath == "" || key == "" {
		return nil
	}
	cacheMu.Lock()
	defer cacheMu.Unlock()

	file, err := readCacheFile(cachePath)
	if err != nil {
		return nil
	}
	entry, ok := file.Schemes[key]
	if !ok || entry.Scheme == "" {
		return nil
	}
	raw := []byte(entry.Scheme)
	factory := NewPaddingFactory(raw)
	if factory == nil {
		return nil
	}
	if entry.MD5 != "" && entry.MD5 != factory.Md5 {
		return nil
	}
	return raw
}

// SaveCachedScheme validates rawScheme and persists it under key. It preserves
// entries for other keys and avoids rewriting when the scheme is unchanged.
func SaveCachedScheme(cachePath, key string, rawScheme []byte) error {
	if cachePath == "" || key == "" {
		return errors.New("empty anytls padding cache path or key")
	}
	factory := NewPaddingFactory(rawScheme)
	if factory == nil {
		return errors.New("invalid anytls padding scheme")
	}

	cacheMu.Lock()
	defer cacheMu.Unlock()

	file, err := readCacheFile(cachePath)
	if err != nil {
		file = &cacheFile{Version: cacheFileVersion, Schemes: make(map[string]cacheEntry)}
	}
	if file.Schemes == nil {
		file.Schemes = make(map[string]cacheEntry)
	}
	if old, ok := file.Schemes[key]; ok && old.Scheme == string(rawScheme) && old.MD5 == factory.Md5 {
		return nil
	}
	file.Version = cacheFileVersion
	file.Schemes[key] = cacheEntry{
		Scheme:    string(rawScheme),
		MD5:       factory.Md5,
		UpdatedAt: time.Now().Unix(),
	}
	return writeCacheFile(cachePath, file)
}

func readCacheFile(cachePath string) (*cacheFile, error) {
	data, err := os.ReadFile(cachePath)
	if err != nil {
		return nil, err
	}
	var file cacheFile
	if err := json.Unmarshal(data, &file); err != nil {
		return nil, err
	}
	if file.Version != cacheFileVersion {
		return nil, errors.New("unsupported anytls padding cache version")
	}
	if file.Schemes == nil {
		file.Schemes = make(map[string]cacheEntry)
	}
	return &file, nil
}

func writeCacheFile(cachePath string, file *cacheFile) error {
	data, err := json.MarshalIndent(file, "", "  ")
	if err != nil {
		return err
	}
	dir := filepath.Dir(cachePath)
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return err
	}
	tmp, err := os.CreateTemp(dir, ".anytls-padding-*.tmp")
	if err != nil {
		return err
	}
	tmpPath := tmp.Name()
	cleanup := func() {
		_ = tmp.Close()
		_ = os.Remove(tmpPath)
	}
	if _, err := tmp.Write(data); err != nil {
		cleanup()
		return err
	}
	if err := tmp.Chmod(0o600); err != nil {
		cleanup()
		return err
	}
	if err := tmp.Close(); err != nil {
		_ = os.Remove(tmpPath)
		return err
	}
	if err := os.Rename(tmpPath, cachePath); err != nil {
		_ = os.Remove(tmpPath)
		return err
	}
	return nil
}
