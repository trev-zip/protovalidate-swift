// Command bench runs protovalidate-go and cel-go on the benchmarks' messages and CEL expressions,
// which the Swift benchmarks (../swift) run too, writes the messages' encodings for both, and
// compares the two's results.
//
//	bench cases DIR                       writes the messages to DIR: cases.tsv, NAME.binpb each
//	bench run [-quick] [-filter RE] DIR   benchmarks DIR's messages, and DIR/cel.tsv's expressions
//	bench compare FILE...                 tabulates the results of runs, in Markdown
//
// A run writes a line per benchmark and implementation: the benchmark, the implementation, the
// median and fastest times per operation in nanoseconds, and what it checks, such as the number
// of violations, which compare marks with "!" where the implementations disagree.
package main

import (
	"flag"
	"fmt"
	"os"
)

func main() {
	if len(os.Args) < 2 {
		usage()
	}
	var err error
	switch os.Args[1] {
	case "cases":
		if len(os.Args) != 3 {
			usage()
		}
		err = writeCases(os.Args[2])
	case "run":
		flags := flag.NewFlagSet("run", flag.ExitOnError)
		quick := flags.Bool("quick", false, "take a few short samples, to check that the benchmarks run")
		filter := flags.String("filter", "", "run only the benchmarks whose names match this regular expression")
		_ = flags.Parse(os.Args[2:])
		if flags.NArg() != 1 {
			usage()
		}
		err = run(flags.Arg(0), *quick, *filter)
	case "compare":
		err = compare(os.Args[2:])
	default:
		usage()
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, "bench:", err)
		os.Exit(1)
	}
}

func usage() {
	fmt.Fprintln(os.Stderr, "usage: bench cases DIR | bench run [-quick] [-filter RE] DIR | bench compare FILE...")
	os.Exit(2)
}
