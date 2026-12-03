package bridge

import (
	"strings"
	"testing"

	"github.com/psimaker/vaultsync/hub/pairing"
)

// #320: the app names a share's folder through these two exports; they are
// pairing's functions, so the app cleans and cuts a label by the same rule
// as pairing (decision 089 point 8).
func TestIssue320_TheAppsLabelFunctionsArePairings(t *testing.T) {
	text := func(cp ...rune) string { return string(cp) }
	for _, s := range []string{
		"", "Notes", "  Notes ", "Notes" + text(0x200b), text(0x202e) + "Home", "a" + text(0x2028) + "b",
		text(0x200b), " " + text(0x200d) + " ", strings.Repeat("n", 300), strings.Repeat("笔", 64),
		strings.Repeat("n", 142) + " mmm", strings.Repeat("n", 140) + text(0x200d) + "x",
		strings.Repeat("n", 130) + text(0x1f3f4, 0xe0067, 0xe0062, 0xe0073, 0xe0063, 0xe0074, 0xe007f),
	} {
		if got, want := CleanLabel(s), pairing.CleanLabel(s); got != want {
			t.Errorf("CleanLabel(%+q) = %+q, pairing's %+q", s, got, want)
		}
		if got, want := CutFolderName(s), pairing.CutFolderName(s); got != want {
			t.Errorf("CutFolderName(%+q) = %+q, pairing's %+q", s, got, want)
		}
		if got := CutFolderName(CleanLabel(s)); len(got) > pairing.MaxFolderNameBytes {
			t.Errorf("CutFolderName(CleanLabel(%+q)) = %+q is %d bytes", s, got, len(got))
		}
	}
	if got := CutFolderName(strings.Repeat("n", 300)); got != strings.Repeat("n", 143) {
		t.Errorf("CutFolderName of 300 letters = %d bytes, want 143", len(got))
	}
}
