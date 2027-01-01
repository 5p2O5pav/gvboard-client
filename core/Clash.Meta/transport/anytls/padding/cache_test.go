package padding

import (
	"fmt"
	"os"
	"path/filepath"
	"sync"
	"testing"
)

func TestPaddingCacheRoundTrip(t *testing.T) {
	cachePath := filepath.Join(t.TempDir(), "anytls-padding-cache.json")
	keyA := CacheKey("a.example:443", []byte("password-a"))
	keyB := CacheKey("b.example:443", []byte("password-b"))
	if keyA == keyB {
		t.Fatal("cache keys must differ for different servers")
	}

	schemeA := []byte("stop=6\n0=31-31\n1=120-200")
	if err := SaveCachedScheme(cachePath, keyA, schemeA); err != nil {
		t.Fatal(err)
	}
	if got := string(LoadCachedScheme(cachePath, keyA)); got != string(schemeA) {
		t.Fatalf("loaded scheme = %q, want %q", got, schemeA)
	}
	if got := LoadCachedScheme(cachePath, keyB); got != nil {
		t.Fatalf("unexpected scheme for unknown key: %q", got)
	}

	schemeB := []byte("stop=3\n0=25-25")
	if err := SaveCachedScheme(cachePath, keyB, schemeB); err != nil {
		t.Fatal(err)
	}
	if got := string(LoadCachedScheme(cachePath, keyA)); got != string(schemeA) {
		t.Fatalf("saving another key changed scheme A: %q", got)
	}
	if got := string(LoadCachedScheme(cachePath, keyB)); got != string(schemeB) {
		t.Fatalf("loaded scheme B = %q, want %q", got, schemeB)
	}
}

func TestPaddingCacheInvalidInputs(t *testing.T) {
	dir := t.TempDir()
	cachePath := filepath.Join(dir, "anytls-padding-cache.json")
	key := CacheKey("a.example:443", []byte("password"))

	if err := SaveCachedScheme(cachePath, key, []byte("0=30-30")); err == nil {
		t.Fatal("expected error for scheme without stop")
	}
	if _, err := os.Stat(cachePath); !os.IsNotExist(err) {
		t.Fatalf("invalid scheme should not create cache file, stat err = %v", err)
	}

	if err := os.WriteFile(cachePath, []byte("{not json"), 0o600); err != nil {
		t.Fatal(err)
	}
	if got := LoadCachedScheme(cachePath, key); got != nil {
		t.Fatalf("corrupt cache should be ignored, got %q", got)
	}

	scheme := []byte("stop=2\n0=30-30")
	if err := SaveCachedScheme(cachePath, key, scheme); err != nil {
		t.Fatal(err)
	}
	if got := string(LoadCachedScheme(cachePath, key)); got != string(scheme) {
		t.Fatalf("cache did not recover after corruption: %q", got)
	}
}

func TestPaddingCacheConcurrentSave(t *testing.T) {
	cachePath := filepath.Join(t.TempDir(), "anytls-padding-cache.json")
	const workers = 16
	schemes := make([][]byte, workers)
	keys := make([]string, workers)
	for i := 0; i < workers; i++ {
		schemes[i] = []byte(fmt.Sprintf("stop=4\n0=30-30\n1=%d-%d", 100+i, 200+i))
		keys[i] = CacheKey(fmt.Sprintf("example%d:443", i), []byte("pw"))
	}

	var wg sync.WaitGroup
	for i := 0; i < workers; i++ {
		wg.Add(1)
		go func(i int) {
			defer wg.Done()
			if err := SaveCachedScheme(cachePath, keys[i], schemes[i]); err != nil {
				t.Errorf("save %d: %v", i, err)
			}
		}(i)
	}
	wg.Wait()

	for i := 0; i < workers; i++ {
		got := string(LoadCachedScheme(cachePath, keys[i]))
		if got == "" {
			t.Fatalf("missing scheme %d after concurrent saves", i)
		}
	}
}
