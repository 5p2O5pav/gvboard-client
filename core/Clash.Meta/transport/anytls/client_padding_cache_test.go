package anytls

import (
	"context"
	"crypto/sha256"
	"path/filepath"
	"testing"
	"time"

	"github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/transport/anytls/padding"

	M "github.com/metacubex/sing/common/metadata"
)

func TestNewClientUsesCachedPaddingScheme(t *testing.T) {
	home := t.TempDir()
	previousHome := constant.Path.HomeDir()
	constant.SetHomeDir(home)
	t.Cleanup(func() { constant.SetHomeDir(previousHome) })

	scheme := []byte("stop=4\n0=31-31\n1=120-200")
	server := M.ParseSocksaddrHostPort("example.com", 443)
	password := "secret"
	pw := sha256.Sum256([]byte(password))
	key := padding.CacheKey(server.String(), pw[:])
	cachePath := filepath.Join(home, paddingCacheFileName)
	if err := padding.SaveCachedScheme(cachePath, key, scheme); err != nil {
		t.Fatal(err)
	}

	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	client := NewClient(ctx, ClientConfig{
		Password: password,
		Server:   server,
	})
	defer client.Close()

	want := padding.NewPaddingFactory(scheme)
	got := client.padding.Load()
	if got == nil || got.Md5 != want.Md5 {
		t.Fatalf("client padding scheme = %v, want %s", got, want.Md5)
	}
}
