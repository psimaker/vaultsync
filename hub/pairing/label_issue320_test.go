package pairing

import (
	"strings"
	"testing"
	"unicode"
	"unicode/utf8"
)

// #320: a vault's name — a label from a Hub, and the name typed for a new
// vault — loses what hides, as a Hub's or a device's name does (061), and is
// never cut: it is counted in characters against MaxVaultName and refused
// past it by whoever takes it (decision 089).

func r(cp ...rune) string { return string(cp) }

// scotland is the flag of Scotland: U+1F3F4, the tags g b s c t, and the
// cancel tag.
var scotland = r(0x1f3f4, 0xe0067, 0xe0062, 0xe0073, 0xe0063, 0xe0074, 0xe007f)

func TestIssue320_CleanLabelDropsWhatHidesAndCutsNothing(t *testing.T) {
	long := strings.Repeat("n", MaxVaultName+1)
	umlauts := "Notizen " + strings.Repeat("ü", 30)
	cjk := strings.Repeat("笔", 40)
	cases := []struct{ in, want string }{
		{"Notes", "Notes"},
		{"  My  Notes \t", "My  Notes"},
		// Past 64 bytes, and past 64 characters: kept whole.
		{long, long},
		{umlauts, umlauts},
		{cjk, cjk},
		// What hides goes: a zero-width space, a mark that reverses, a line
		// separator, a control that starts a terminal sequence, a soft
		// hyphen, a byte order mark, a direction mark.
		{"Notes" + r(0x200b), "Notes"},
		{r(0x202e) + "Home", "Home"},
		{"a" + r(0x2028) + "b", "ab"},
		{r(0x9b) + "31m" + "Red", "31mRed"},
		{"No" + r(0xad) + "tes", "Notes"},
		{r(0xfeff) + "Notes", "Notes"},
		{"Notes" + r(0x200e), "Notes"},
		// Dropped first, trimmed after: the space it stood beside goes too.
		{r(0x200f) + " Notes " + r(0x200f), "Notes"},
		// What a name is written with stays.
		{"a" + r(0x200d) + "b", "a" + r(0x200d) + "b"},
		{"x" + r(0x200c) + "y", "x" + r(0x200c) + "y"},
		{scotland + " Trip", scotland + " Trip"},
		// Nothing to show: no name.
		{" " + r(0x200c) + " " + r(0x200d), ""},
		{r(0x200b), ""},
		{"", ""},
		// Bytes that are no UTF-8 come out as U+FFFD.
		{"a\xffb", "a" + r(0xfffd) + "b"},
	}
	for _, c := range cases {
		if got := CleanLabel(c.in); got != c.want {
			t.Errorf("CleanLabel(%+q) = %+q, want %+q", c.in, got, c.want)
		}
	}
	if MaxVaultName != 64 {
		t.Fatalf("MaxVaultName = %d: the Hub has taken 64 characters since its first release", MaxVaultName)
	}
}

// sanitizeNameBefore320 is SanitizeName as it was before #320 built it from
// CleanLabel, with the helpers it called then copied below as they were: the
// fuzz target holds the two equal, so a Hub's and a device's name are cleaned
// and cut as before, and a later change to a live helper cannot move this
// side with it.
func sanitizeNameBefore320(name string) string {
	out := strings.TrimSpace(withoutHiddenBefore320(name))
	out = strings.TrimSpace(cutToBefore320(out, 64))
	if drawsNothingBefore320(out) {
		return ""
	}
	return out
}

// The helpers as they were on main before #320.

func withoutHiddenBefore320(text string) string {
	var b strings.Builder
	flag := false // inside the tags that follow U+1F3F4 in an emoji flag
	for _, r := range text {
		switch {
		case flag && flagTagBefore320(r):
			flag = r != cancelTagBefore320
		case hidesBefore320(r):
			flag = false
			continue
		default:
			flag = r == blackFlagBefore320
		}
		b.WriteRune(r)
	}
	return b.String()
}

func cutToBefore320(text string, limit int) string {
	if len(text) <= limit {
		return text
	}
	end := limit
	for end > 0 && !utf8.RuneStart(text[end]) {
		end--
	}
	return text[:end]
}

func drawsNothingBefore320(text string) bool {
	return strings.TrimFunc(text, func(r rune) bool { return unicode.IsSpace(r) || joinerBefore320(r) }) == ""
}

func hidesBefore320(r rune) bool {
	if joinerBefore320(r) {
		return false
	}
	return unicode.IsControl(r) || unicode.In(r, unicode.Cf, unicode.Zl, unicode.Zp)
}

func joinerBefore320(r rune) bool { return r == 0x200c || r == 0x200d }

const (
	blackFlagBefore320 = 0x1f3f4
	cancelTagBefore320 = 0xe007f
)

func flagTagBefore320(r rune) bool {
	return r >= 0xe0030 && r <= 0xe0039 || r >= 0xe0061 && r <= 0xe007a || r == cancelTagBefore320
}

func FuzzIssue320_CleanLabel(f *testing.F) {
	for _, s := range []string{
		"", "Notes", " Notes ", strings.Repeat("ü", 40), strings.Repeat("n", 70),
		strings.Repeat("笔", 30) + r(0x200b), r(0x202e) + "Home", "a" + r(0x2028) + "b",
		scotland + scotland, r(0x1f3f4) + r(0xe0067), strings.Repeat(r(0x200d), 40) + "x",
		strings.Repeat(" ", 63) + "é", "a\xffb", r(0x9b, 0x85, 0x7f),
	} {
		f.Add(s)
	}
	f.Fuzz(func(t *testing.T, s string) {
		if got, want := SanitizeName(s), sanitizeNameBefore320(s); got != want {
			t.Fatalf("SanitizeName(%+q) = %+q, before #320 %+q", s, got, want)
		}
		c := CleanLabel(s)
		if !utf8.ValidString(c) {
			t.Fatalf("CleanLabel(%+q) = %+q is no valid text", s, c)
		}
		if CleanLabel(c) != c || withoutHidden(c) != c {
			t.Fatalf("CleanLabel(%+q) = %+q still holds what it drops", s, c)
		}
		if c != strings.TrimSpace(c) || (c != "" && drawsNothing(c)) {
			t.Fatalf("CleanLabel(%+q) = %+q begins or ends with a space, or shows nothing", s, c)
		}
		// Nothing is cut: a Hub's or a device's name is the label's first
		// 64 bytes, and the label is everything that does not hide.
		if n := SanitizeName(s); !strings.HasPrefix(c, n) {
			t.Fatalf("SanitizeName(%+q) = %+q is not where CleanLabel's %+q begins", s, n, c)
		}
		if drawsNothing(strings.TrimSpace(withoutHidden(s))) != (c == "") {
			t.Fatalf("CleanLabel(%+q) = %+q drops or keeps a name it should not", s, c)
		}
	})
}

// #320: a folder made from a vault's label is named by the cleaned label, cut
// to at most 143 bytes between two characters (decision 089 point 8).

func TestIssue320_CutFolderNameCutsTo143BytesBetweenTwoCharacters(t *testing.T) {
	n := func(k int) string { return strings.Repeat("n", k) }
	zwj, zwnj := r(0x200d), r(0x200c)
	cases := []struct{ name, in, want string }{
		{"short", "Notes", "Notes"},
		{"exactly 143 bytes", n(143), n(143)},
		{"144 bytes", n(144), n(143)},
		{"300 bytes", n(300), n(143)},
		{"three-byte letters: 47 fit", strings.Repeat("笔", 64), strings.Repeat("笔", 47)},
		{"never through a character", n(142) + "é", n(142)},
		{"a letter whose mark does not fit goes with it", n(142) + "e" + r(0x301), n(142)},
		{"so does one whose second mark does not fit", n(140) + "e" + r(0x301) + r(0x302), n(140)},
		{"a variation selector is a mark too", n(140) + r(0x2764) + r(0xfe0f), n(140)},
		{"a letter whose marks all fit stays", n(139) + "e" + r(0x301) + "xyz", n(139) + "e" + r(0x301) + "x"},
		{"a cut among one letter's marks leaves nothing of it", "e" + strings.Repeat(r(0x301), 72), ""},
		{"a space the cut leaves at the end goes", n(142) + " mmm", n(142)},
		{"a joiner the cut leaves at the end goes", n(140) + zwj + "x", n(140)},
		{"so does the other joiner", n(140) + zwnj + "x", n(140)},
		{"a flag cut before its cancel tag keeps the black flag", n(130) + scotland, n(130) + r(0x1f3f4)},
		{"a whole flag stays", n(115) + scotland + "x", n(115) + scotland},
		{"a whole flag inside the cut stays", n(100) + scotland + n(20), n(100) + scotland + n(15)},
		{"a cut that leaves only joiners leaves nothing", strings.Repeat(zwj, 48) + "x", ""},
		{"what fits keeps its joiner", n(140) + zwj, n(140) + zwj},
		{"empty", "", ""},
	}
	for _, c := range cases {
		if got := CutFolderName(c.in); got != c.want {
			t.Errorf("%s: CutFolderName(%+q) = %+q, want %+q", c.name, c.in, got, c.want)
		}
	}
	if MaxFolderNameBytes != 143 {
		t.Fatalf("MaxFolderNameBytes = %d: decision 089 point 8 names 143 bytes, the longest name eCryptfs takes", MaxFolderNameBytes)
	}
}

func FuzzIssue320_CutFolderName(f *testing.F) {
	for _, s := range []string{
		"", "Notes", strings.Repeat("n", 143), strings.Repeat("n", 144), strings.Repeat("笔", 64),
		strings.Repeat("n", 142) + "é", strings.Repeat("n", 142) + " mmm", strings.Repeat("n", 140) + r(0x200d) + "x",
		strings.Repeat("n", 130) + scotland, strings.Repeat("n", 115) + scotland + "x", strings.Repeat(r(0x200d), 48) + "x",
		strings.Repeat(scotland, 6), strings.Repeat("😀", 40) + r(0x202e), "a\xffb",
		strings.Repeat("n", 142) + "e" + r(0x301), strings.Repeat("n", 140) + "e" + r(0x301) + r(0x302),
		strings.Repeat("e"+r(0x301), 80), strings.Repeat(r(0x301), 72),
	} {
		f.Add(s)
	}
	trailing := func(r rune) bool {
		return unicode.IsSpace(r) || joiner(r) || flagTag(r) && r != cancelTag
	}
	f.Fuzz(func(t *testing.T, s string) {
		c := CleanLabel(s)
		got := CutFolderName(c)
		if len(got) > MaxFolderNameBytes || !utf8.ValidString(got) {
			t.Fatalf("CutFolderName(%+q) = %+q: %d bytes, or no valid text", c, got, len(got))
		}
		if !strings.HasPrefix(c, got) {
			t.Fatalf("CutFolderName(%+q) = %+q is not where the name begins", c, got)
		}
		if len(c) <= MaxFolderNameBytes && got != c {
			t.Fatalf("CutFolderName(%+q) = %+q changed a name that fits", c, got)
		}
		if CutFolderName(got) != got || CleanLabel(got) != got {
			t.Fatalf("CutFolderName(%+q) = %+q changes when cut or cleaned again", c, got)
		}
		if len(c) > MaxFolderNameBytes && got != "" {
			if last, _ := utf8.DecodeLastRuneInString(got); trailing(last) {
				t.Fatalf("CutFolderName(%+q) = %+q ends in what draws nothing", c, got)
			}
		}
		// An empty result is the ID's turn, whatever came first.
		if len(c) > MaxFolderNameBytes && got != "" {
			if next, _ := utf8.DecodeRuneInString(c[len(got):]); unicode.Is(unicode.M, next) {
				t.Fatalf("CutFolderName(%+q) = %+q ends right before a mark, %+q", c, got, next)
			}
		}
		// Whatever it is given, the cut is at most 143 bytes and where the
		// name begins.
		if raw := CutFolderName(s); len(raw) > MaxFolderNameBytes || !strings.HasPrefix(s, raw) {
			t.Fatalf("CutFolderName(%+q) = %+q", s, raw)
		}
	})
}
