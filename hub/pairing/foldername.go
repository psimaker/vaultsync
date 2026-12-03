package pairing

import (
	"strings"
	"unicode"
)

// MaxFolderNameBytes bounds the name of a folder made from a vault's label
// (decision 089 point 8). 143 bytes is the longest name eCryptfs takes, an
// encrypted home directory on Linux; ext4 and btrfs take 255 bytes and APFS
// 255 UTF-16 units, so a clash's " (2)" still fits on all of them.
const MaxFolderNameBytes = 143

// CutFolderName returns the name of a folder made from a vault's cleaned
// label — CleanLabel's, after the platform's own rules for separators — at
// most MaxFolderNameBytes bytes long. A name that fits comes back as it is.
// A longer one is cut between two characters, and loses at its end what a
// cut can leave there that draws nothing: spaces, joiners, and the tags of a
// flag whose cancel tag was cut off (the black flag itself stays). A name
// with nothing left is the empty string, and the caller names the folder by
// the vault's ID.
func CutFolderName(name string) string {
	if len(name) <= MaxFolderNameBytes {
		return name
	}
	return strings.TrimRightFunc(cutTo(name, MaxFolderNameBytes), func(r rune) bool {
		return unicode.IsSpace(r) || joiner(r) || flagTag(r) && r != cancelTag
	})
}
