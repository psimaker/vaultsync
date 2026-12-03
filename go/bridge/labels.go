package bridge

import "github.com/psimaker/vaultsync/hub/pairing"

// CleanLabel returns a vault's label without what hides, as the Hub, the
// desktop agent and the pairing client clean it (pairing.CleanLabel). The app
// names a share's folder by it (#320, decision 089 point 8).
func CleanLabel(label string) string {
	return pairing.CleanLabel(label)
}

// CutFolderName returns the name of a folder made from a cleaned label, cut
// to at most pairing.MaxFolderNameBytes bytes between two characters
// (pairing.CutFolderName). The app cuts a share's folder name by it (#320,
// decision 089 point 8); the cut is pairing's, each device's own rules for
// a folder's name come before it.
func CutFolderName(name string) string {
	return pairing.CutFolderName(name)
}
