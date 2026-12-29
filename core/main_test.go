package core

import (
	"os"
	"testing"

	"github.com/metacubex/mihomo/component/profile/cachefile"
	"github.com/metacubex/mihomo/constant"
)

// cachefile.Cache keeps its bbolt handle open for the life of the process.
// Open it once in a directory outside t.TempDir so Windows can remove each
// test's temporary home without hitting a sharing violation.
func TestMain(m *testing.M) {
	home, err := os.MkdirTemp("", "gvboard-core-test-cache-")
	if err != nil {
		os.Exit(1)
	}
	previous := constant.Path.HomeDir()
	constant.SetHomeDir(home)
	cache := cachefile.Cache()
	constant.SetHomeDir(previous)

	code := m.Run()
	if cache != nil && cache.DB != nil {
		_ = cache.Close()
	}
	_ = os.RemoveAll(home)
	os.Exit(code)
}
