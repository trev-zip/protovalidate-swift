package main

import (
	"bytes"
	"fmt"
	"math"
	"os"
	"path/filepath"
	"strings"

	"google.golang.org/protobuf/proto"

	benchv1 "trev.zip/llc/protovalidate-swift/bench/gen/bench/v1"
)

// A message to validate, which is valid or breaks rules.
type testCase struct {
	name    string
	valid   bool
	message proto.Message
}

func cases() []testCase {
	address := func() *benchv1.Address {
		return &benchv1.Address{Line1: "1 Main Street", City: "Springfield", PostalCode: "12345", Country: "US"}
	}
	tags := func(n int) []string {
		tags := make([]string, n)
		for i := range tags {
			tags[i] = fmt.Sprintf("tag-%03d", i)
		}
		return tags
	}
	values := func(n int) []int64 {
		values := make([]int64, n)
		for i := range values {
			values[i] = int64(i) * 1000
		}
		return values
	}
	scores := func(n int) map[string]int32 {
		scores := make(map[string]int32, n)
		for i := range n {
			scores[fmt.Sprintf("key-%03d", i)] = int32(i % 101)
		}
		return scores
	}
	items := func(n int) []*benchv1.Item {
		items := make([]*benchv1.Item, n)
		for i := range items {
			items[i] = &benchv1.Item{Sku: fmt.Sprintf("SKU-%04d", i), Quantity: uint32(i + 1)}
		}
		return items
	}
	return []testCase{
		{"scalars_valid", true, &benchv1.Scalars{
			Name:    "Alice",
			Email:   "alice@example.com",
			Id:      "d9428888-122b-11e1-b85c-61cd3cbb3210",
			Age:     42,
			Count:   1234,
			Score:   87.5,
			Status:  benchv1.Status_STATUS_ACTIVE,
			Country: "US",
			Token:   bytes.Repeat([]byte{0xab}, 16),
			Slug:    "hello-world-42",
		}},
		{"scalars_invalid", false, &benchv1.Scalars{
			Name:    "",
			Email:   "not an email",
			Id:      "not a uuid",
			Age:     200,
			Count:   2000000,
			Score:   math.Inf(1),
			Status:  benchv1.Status_STATUS_UNSPECIFIED,
			Country: "XX",
			Token:   []byte{1, 2, 3},
			Slug:    "Hello World",
		}},
		{"nested_valid", true, &benchv1.Order{
			Id:       "d9428888-122b-11e1-b85c-61cd3cbb3210",
			Customer: &benchv1.Customer{Name: "Alice", Email: "alice@example.com", Address: address()},
			Shipping: address(),
			Billing:  address(),
		}},
		{"nested_invalid", false, &benchv1.Order{
			Id: "not a uuid",
			Customer: &benchv1.Customer{
				Name:    "",
				Email:   "not an email",
				Address: &benchv1.Address{Line1: "", City: "", PostalCode: "abc", Country: "USA"},
			},
			Billing: &benchv1.Address{Line1: "1 Main Street", City: "Springfield", PostalCode: "1", Country: "US"},
		}},
		{"collections_small_valid", true, &benchv1.Collections{
			Tags:   tags(5),
			Values: values(5),
			Scores: scores(3),
			Items:  items(2),
		}},
		{"collections_large_valid", true, &benchv1.Collections{
			Tags:   tags(100),
			Values: values(100),
			Scores: scores(100),
			Items:  items(50),
		}},
		{"collections_invalid", false, &benchv1.Collections{
			Tags:   []string{"a", "b", "a", "", strings.Repeat("x", 33)},
			Values: []int64{1, -2, 3},
			Scores: map[string]int32{"": 1, "high": 101, "low": -1},
		}},
		{"custom_valid", true, &benchv1.Custom{
			Start:    1,
			End:      10,
			Total:    100,
			Discount: 10,
			Username: "alice",
			Emails:   []string{"alice@example.com", "bob@example.com", "carol@example.com"},
		}},
		{"custom_invalid", false, &benchv1.Custom{
			Start:    10,
			End:      1,
			Total:    100,
			Discount: 200,
			Username: "Al",
			Emails:   []string{"alice@example.com", "not an email"},
		}},
		{"formats_valid", true, &benchv1.Formats{
			Hostname:    "api.example.com",
			Ip:          "2001:db8::1",
			Uri:         "https://example.com/path/to?q=1#frag",
			Address:     "10.0.0.1",
			HostAndPort: "example.com:8443",
			Ulid:        "01ARZ3NDEKTSV4RRFFQ69G5FAV",
			Prefix:      "10.0.0.0/8",
		}},
		{"formats_invalid", false, &benchv1.Formats{
			Hostname:    "-bad-.example.com",
			Ip:          "999.1.1.1",
			Uri:         "not a uri",
			Address:     "",
			HostAndPort: "example.com",
			Ulid:        "01ARZ3NDEKTSV4RRFFQ69G5FAI",
			Prefix:      "10.0.0.1/8",
		}},
		{"no_rules", true, &benchv1.NoRules{Name: "anything", Value: 1}},
	}
}

// writeCases writes each case's encoding to DIR/NAME.binpb, and DIR/cases.tsv: a line per case
// with its name, its message's type, and "valid" or "invalid".
func writeCases(dir string) error {
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return err
	}
	var index strings.Builder
	for _, c := range cases() {
		encoded, err := proto.MarshalOptions{Deterministic: true}.Marshal(c.message)
		if err != nil {
			return err
		}
		if err := os.WriteFile(filepath.Join(dir, c.name+".binpb"), encoded, 0o644); err != nil {
			return err
		}
		validity := "invalid"
		if c.valid {
			validity = "valid"
		}
		fmt.Fprintf(&index, "%s\t%s\t%s\n", c.name, c.message.ProtoReflect().Descriptor().FullName(), validity)
	}
	return os.WriteFile(filepath.Join(dir, "cases.tsv"), []byte(index.String()), 0o644)
}
