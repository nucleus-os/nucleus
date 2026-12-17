package environment

import "strings"

// compareVersions orders two Debian package versions as dpkg does: by
// epoch, then upstream version, then revision. It returns a negative
// number when a is earlier, zero when they are equal, and a positive
// number when a is later.
func compareVersions(a, b string) int {
	epochA, restA := splitEpoch(a)
	epochB, restB := splitEpoch(b)
	if order := compareParts(epochA, epochB); order != 0 {
		return order
	}
	upstreamA, revisionA := splitRevision(restA)
	upstreamB, revisionB := splitRevision(restB)
	if order := compareParts(upstreamA, upstreamB); order != 0 {
		return order
	}
	return compareParts(revisionA, revisionB)
}

func splitEpoch(version string) (epoch, rest string) {
	if epoch, rest, found := strings.Cut(version, ":"); found {
		return epoch, rest
	}
	return "0", version
}

// splitRevision cuts a version at its last hyphen. A version without one
// has the revision dpkg treats as earliest.
func splitRevision(version string) (upstream, revision string) {
	if upstream, revision, found := strings.CutLast(version, "-"); found {
		return upstream, revision
	}
	return version, "0"
}

// compareParts compares two version parts by alternating runs: the
// non-digits lexically under dpkg's ordering, then the digits by value.
func compareParts(a, b string) int {
	for a != "" || b != "" {
		var prefixA, prefixB string
		prefixA, a = cutRun(a, false)
		prefixB, b = cutRun(b, false)
		for i := 0; i < len(prefixA) || i < len(prefixB); i++ {
			if order := rank(prefixA, i) - rank(prefixB, i); order != 0 {
				return order
			}
		}
		var digitsA, digitsB string
		digitsA, a = cutRun(a, true)
		digitsB, b = cutRun(b, true)
		digitsA, digitsB = strings.TrimLeft(digitsA, "0"), strings.TrimLeft(digitsB, "0")
		if len(digitsA) != len(digitsB) {
			return len(digitsA) - len(digitsB)
		}
		if order := strings.Compare(digitsA, digitsB); order != 0 {
			return order
		}
	}
	return 0
}

// cutRun splits off the leading run of digits, or of non-digits.
func cutRun(text string, digits bool) (run, rest string) {
	end := 0
	for end < len(text) && (text[end] >= '0' && text[end] <= '9') == digits {
		end++
	}
	return text[:end], text[end:]
}

// rank is a character's place in dpkg's ordering: a tilde before the end
// of the part, the end before letters, and letters before everything else.
func rank(text string, at int) int {
	if at >= len(text) {
		return 0
	}
	switch c := text[at]; {
	case c == '~':
		return -1
	case c >= 'A' && c <= 'Z', c >= 'a' && c <= 'z':
		return int(c)
	default:
		return int(c) + 256
	}
}

// satisfies reports whether version stands in relation to constraint. An
// empty relation is satisfied by every version.
func satisfies(version, relation, constraint string) bool {
	order := compareVersions(version, constraint)
	switch relation {
	case "":
		return true
	case "<<":
		return order < 0
	case "<=", "<":
		return order <= 0
	case "=":
		return order == 0
	case ">=", ">":
		return order >= 0
	case ">>":
		return order > 0
	}
	return false
}
