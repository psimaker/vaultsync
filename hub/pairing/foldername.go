package pairing

import (
	"strings"
	"unicode"
	"unicode/utf8"
)

// MaxFolderNameBytes bounds the name of a folder made from a vault's label
// (decision 089 point 8). 143 bytes is the longest name eCryptfs takes, an
// encrypted home directory on Linux; ext4 and btrfs take 255 bytes and APFS
// 255 UTF-16 units, so a clash's " (2)" still fits on all of them.
const MaxFolderNameBytes = 143

// CutFolderName returns the name of a folder made from a vault's cleaned
// label — CleanLabel's, after the platform's own rules for separators — at
// most MaxFolderNameBytes bytes long. A name that fits comes back as it is.
// A longer one is cut between two characters, never right before a combining
// mark: a letter whose marks do not all fit goes with them, so the cut never
// leaves a letter without its accent. The name then loses at its end what a
// cut can leave there that draws nothing: spaces, joiners, and the tags of a
// flag whose cancel tag was cut off (the black flag itself stays). A name
// with nothing left is the empty string, and the caller names the folder by
// the vault's ID. The cut does not see whole emoji or syllables beyond that:
// it can keep half of a flag's pair of letters, and a label written composed
// and decomposed can give two names (decision 089, "Not covered").
func CutFolderName(name string) string {
	if len(name) <= MaxFolderNameBytes {
		return name
	}
	cut := cutTo(name, MaxFolderNameBytes)
	for cut != "" {
		if next, _ := utf8.DecodeRuneInString(name[len(cut):]); !unicode.Is(unicode.M, next) {
			break
		}
		_, size := utf8.DecodeLastRuneInString(cut)
		cut = cut[:len(cut)-size]
	}
	return strings.TrimRightFunc(cut, func(r rune) bool {
		return unicode.IsSpace(r) || joiner(r) || flagTag(r) && r != cancelTag
	})
}
