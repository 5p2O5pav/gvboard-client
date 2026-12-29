package adapter

import (
	"testing"

	"github.com/metacubex/mihomo/adapter/outbound"
)

func TestMarkDeadForTestUrlCreatesTestUrlState(t *testing.T) {
	proxy := NewProxy(outbound.NewDirectWithOption(outbound.DirectOption{Name: "node"}))
	const url = "http://example.test/generate_204"

	if !proxy.AliveForTestUrl(url) {
		t.Fatal("new proxy should be alive before any test")
	}

	proxy.MarkDeadForTestUrl(url)

	if proxy.AliveForTestUrl(url) {
		t.Fatal("proxy should be dead for the test URL after MarkDeadForTestUrl")
	}
	if history := proxy.DelayHistoryForTestUrl(url); len(history) == 0 {
		t.Fatal("MarkDeadForTestUrl should record a failed history entry for the test URL")
	}
}
