package main

import (
	"bufio"
	"fmt"
	"os"
	"strconv"
	"strings"
)

// The implementations a comparison has columns for, in order, and their headings.
var implementations = []struct{ name, heading string }{
	{"swift", "Swift"},
	{"go", "Go"},
	{"go-decode", "Go, decoding"},
	{"go-cel", "Go, CEL rules"},
}

type result struct {
	median float64
	check  string
}

// compare writes a Markdown table of the results of runs, a row per benchmark, with the ratio of
// Swift's median time to Go's (decoding the message too, where Go validates one). The results
// whose checks disagree with Swift's, and the benchmarks Swift has no result for, are marked with
// "!", and fail the comparison.
func compare(paths []string) error {
	var order []string
	results := map[string]map[string]result{}
	for _, path := range paths {
		file, err := os.Open(path)
		if err != nil {
			return err
		}
		scanner := bufio.NewScanner(file)
		for scanner.Scan() {
			fields := strings.Split(scanner.Text(), "\t")
			if len(fields) != 5 {
				file.Close()
				return fmt.Errorf("%s: malformed line %q", path, scanner.Text())
			}
			median, err := strconv.ParseFloat(fields[2], 64)
			if err != nil {
				file.Close()
				return fmt.Errorf("%s: %w", path, err)
			}
			if results[fields[0]] == nil {
				order = append(order, fields[0])
				results[fields[0]] = map[string]result{}
			}
			results[fields[0]][fields[1]] = result{median, fields[4]}
		}
		file.Close()
		if err := scanner.Err(); err != nil {
			return err
		}
	}

	out := bufio.NewWriter(os.Stdout)
	defer out.Flush()
	fmt.Fprint(out, "| Benchmark |")
	for _, impl := range implementations {
		fmt.Fprintf(out, " %s |", impl.heading)
	}
	fmt.Fprint(out, " Swift / Go |\n|---|")
	for range implementations {
		fmt.Fprint(out, "--:|")
	}
	fmt.Fprint(out, "--:|\n")
	disagree := false
	for _, name := range order {
		row := results[name]
		swift, hasSwift := row["swift"]
		fmt.Fprintf(out, "| `%s` |", name)
		for _, impl := range implementations {
			r, ok := row[impl.name]
			switch {
			case !ok && impl.name == "swift":
				disagree = true
				fmt.Fprint(out, " ! missing |")
			case !ok:
				fmt.Fprint(out, " |")
			case hasSwift && r.check != swift.check:
				disagree = true
				fmt.Fprintf(out, " %s ! `%s` |", duration(r.median), r.check)
			default:
				fmt.Fprintf(out, " %s |", duration(r.median))
			}
		}
		base, ok := row["go-decode"]
		if !ok {
			base, ok = row["go"]
		}
		if hasSwift && ok && base.median > 0 {
			fmt.Fprintf(out, " %s |\n", ratio(swift.median/base.median))
		} else {
			fmt.Fprint(out, " |\n")
		}
	}
	if disagree {
		fmt.Fprint(out, "\n! Swift's result differs, or Swift has none.\n")
		return fmt.Errorf("the implementations disagree")
	}
	return nil
}

// ratio formats a ratio to two significant digits, or as a whole number.
func ratio(r float64) string {
	if r >= 10 {
		return fmt.Sprintf("%.0f×", r)
	}
	return strconv.FormatFloat(r, 'g', 2, 64) + "×"
}

// duration formats nanoseconds in the largest unit that keeps them at least 1.
func duration(ns float64) string {
	switch {
	case ns >= 1e9:
		return fmt.Sprintf("%.2f s", ns/1e9)
	case ns >= 1e6:
		return fmt.Sprintf("%.2f ms", ns/1e6)
	case ns >= 1e3:
		return fmt.Sprintf("%.2f µs", ns/1e3)
	default:
		return fmt.Sprintf("%.0f ns", ns)
	}
}
