package device

import (
	"testing"
	"time"
)

func TestReadingCacheReadsAgainOnlyAfterItsMaximumAge(t *testing.T) {
	var c readingCache
	reads := 0
	read := func() map[string]any { reads++; return map[string]any{"n": reads} }

	c.get(time.Hour, read)
	if v := c.get(time.Hour, read); v["n"] != 1 || reads != 1 {
		t.Fatalf("read again within the maximum age: %v, %d reads", v, reads)
	}
	if v := c.get(0, read); v["n"] != 2 {
		t.Fatalf("did not read again past the maximum age: %v", v)
	}
	c.put(map[string]any{"n": 9})
	if v := c.get(time.Hour, read); v["n"] != 9 || reads != 2 {
		t.Fatalf("a put value was not kept: %v", v)
	}
}
