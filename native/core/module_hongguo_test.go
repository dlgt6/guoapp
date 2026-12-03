package core

import (
	"path/filepath"
	"testing"
)

func TestBundledHongguoModuleLoads(t *testing.T) {
	module, err := readModule(filepath.Join("..", "..", "bundled-modules", "hongguo"))
	if err != nil {
		t.Fatal(err)
	}
	if module.manifest.ID != "hongguo" || module.manifest.Version == "" {
		t.Fatalf("unexpected hongguo manifest: %+v", module.manifest)
	}
	provider := module.provider(&moduleTestHost{state: map[string][]byte{}})
	if provider.Descriptor().ID != "hongguo" {
		t.Fatalf("provider = %q", provider.Descriptor().ID)
	}
	if !module.validCategory("short_play") {
		t.Fatal("hongguo category validation failed")
	}
	if module.validCategory("not-a-hongguo-category") {
		t.Fatal("hongguo accepted an invalid category")
	}
}
