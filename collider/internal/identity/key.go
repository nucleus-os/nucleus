// Package identity describes the effective inputs to reusable Collider tasks.
package identity

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"slices"
	"strings"
)

type Source struct {
	Path   string `json:"path"`
	Mode   string `json:"mode"`
	Object string `json:"object"`
}

type Inputs struct {
	Task      string            `json:"task"`
	Role      string            `json:"role"`
	Arguments []string          `json:"arguments"`
	Outputs   []string          `json:"outputs"`
	Sources   []Source          `json:"sources"`
	Tools     map[string]string `json:"tools"`
	Consumed  map[string]string `json:"consumed"`
}

func (inputs Inputs) Key() (string, []byte, error) {
	inputs.Sources = append([]Source{}, inputs.Sources...)
	inputs.Outputs = append([]string{}, inputs.Outputs...)
	inputs.Arguments = append([]string{}, inputs.Arguments...)
	slices.SortFunc(inputs.Sources, func(left, right Source) int {
		return strings.Compare(left.Path, right.Path)
	})
	slices.Sort(inputs.Outputs)
	if inputs.Tools == nil {
		inputs.Tools = map[string]string{}
	}
	if inputs.Consumed == nil {
		inputs.Consumed = map[string]string{}
	}
	encoded, err := json.Marshal(inputs)
	if err != nil {
		return "", nil, err
	}
	digest := sha256.Sum256(encoded)
	return hex.EncodeToString(digest[:]), encoded, nil
}
