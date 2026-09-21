package main

import (
	"strings"
	"testing"
)

func TestProbesOnHost(t *testing.T) {
	for _, p := range runAllProbes() {
		t.Log(p)
		if strings.Contains(p, "FAIL") {
			t.Errorf("probe failed: %s", p)
		}
	}
}
