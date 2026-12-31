// Tests run against miniredis: a Redis server written in Go that runs
// inside the test, so no real Redis is needed. FastForward moves its
// clock, so "wait 15 minutes" takes no time.
package loginlimit

import (
	"context"
	"testing"
	"time"

	"github.com/alicebob/miniredis/v2"
	"github.com/redis/go-redis/v9"
)

const (
	email  = "ali@example.com"
	window = 15 * time.Minute
)

func newLimiter(t *testing.T) (*Limiter, *miniredis.Miniredis) {
	t.Helper()
	server := miniredis.RunT(t)
	client := redis.NewClient(&redis.Options{Addr: server.Addr()})
	t.Cleanup(func() { _ = client.Close() })
	return New(client, 3, window), server
}

func blocked(t *testing.T, l *Limiter) time.Duration {
	t.Helper()
	wait, err := l.Blocked(context.Background(), email)
	if err != nil {
		t.Fatalf("Blocked: %v", err)
	}
	return wait
}

func fail(t *testing.T, l *Limiter, times int) {
	t.Helper()
	for range times {
		if err := l.Fail(context.Background(), email); err != nil {
			t.Fatalf("Fail: %v", err)
		}
	}
}

func TestBlocksAfterMaxFailures(t *testing.T) {
	l, server := newLimiter(t)

	fail(t, l, 2)
	if wait := blocked(t, l); wait != 0 {
		t.Fatalf("blocked after 2 of 3 failures (wait %v)", wait)
	}

	fail(t, l, 1)
	if wait := blocked(t, l); wait <= 0 || wait > window {
		t.Fatalf("wait = %v, want between 0 and %v", wait, window)
	}

	// What it looks like in Redis: a counter with an expiry.
	if got, _ := server.Get("login:fail:" + email); got != "3" {
		t.Errorf("counter = %q, want 3", got)
	}
	if ttl := server.TTL("login:fail:" + email); ttl != window {
		t.Errorf("TTL = %v, want %v", ttl, window)
	}
}

func TestLaterFailuresDoNotExtendTheWindow(t *testing.T) {
	l, server := newLimiter(t)

	fail(t, l, 1)
	server.FastForward(10 * time.Minute)
	fail(t, l, 1)

	if ttl := server.TTL("login:fail:" + email); ttl != 5*time.Minute {
		t.Errorf("TTL = %v, want 5m (counted from the first failure)", ttl)
	}
}

func TestTheKeyExpiresByItself(t *testing.T) {
	l, server := newLimiter(t)

	fail(t, l, 3)
	server.FastForward(window)

	if server.Exists("login:fail:" + email) {
		t.Error("the key still exists after the window")
	}
	if wait := blocked(t, l); wait != 0 {
		t.Errorf("still blocked after the window (wait %v)", wait)
	}
}

func TestResetForgetsTheFailures(t *testing.T) {
	l, _ := newLimiter(t)

	fail(t, l, 2)
	if err := l.Reset(context.Background(), email); err != nil {
		t.Fatalf("Reset: %v", err)
	}
	fail(t, l, 2) // 2 new failures: still under the limit of 3
	if wait := blocked(t, l); wait != 0 {
		t.Errorf("blocked after a reset (wait %v)", wait)
	}
}

func TestEachEmailHasItsOwnCount(t *testing.T) {
	l, _ := newLimiter(t)

	fail(t, l, 3)
	wait, err := l.Blocked(context.Background(), "someone-else@example.com")
	if err != nil {
		t.Fatal(err)
	}
	if wait != 0 {
		t.Error("another email is blocked too")
	}
}

// When Redis is down the limiter reports an error; the handler then
// lets the login through (fail open).
func TestRedisDownIsAnError(t *testing.T) {
	l, server := newLimiter(t)
	server.Close()

	if _, err := l.Blocked(context.Background(), email); err == nil {
		t.Error("Blocked: want an error")
	}
	if err := l.Fail(context.Background(), email); err == nil {
		t.Error("Fail: want an error")
	}
}

func TestNewClientParsesTheURL(t *testing.T) {
	client, err := NewClient("redis://:secret@localhost:6379/0")
	if err != nil {
		t.Fatalf("NewClient: %v", err)
	}
	defer client.Close()
	if opts := client.Options(); opts.Addr != "localhost:6379" || opts.Password != "secret" {
		t.Errorf("addr/password = %q/%q", opts.Addr, opts.Password)
	}

	if _, err := NewClient("not a url"); err == nil {
		t.Error("want an error for a bad URL")
	}
}
