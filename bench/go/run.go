package main

import (
	"bufio"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"

	"buf.build/go/protovalidate"
	"cel.dev/cel-go/cel"
	"cel.dev/cel-go/common/types"
	"cel.dev/cel-go/common/types/ref"
	"cel.dev/cel-go/interpreter"
	"google.golang.org/protobuf/proto"
	"google.golang.org/protobuf/reflect/protoreflect"
	"google.golang.org/protobuf/reflect/protoregistry"
)

// How long each sample runs, and how many are taken.
type sampling struct {
	sample  time.Duration
	samples int
}

type runner struct {
	sampling
	filter *regexp.Regexp
	out    *bufio.Writer
}

func run(dir string, quick bool, filter string) error {
	r := runner{sampling: sampling{20 * time.Millisecond, 25}, out: bufio.NewWriter(os.Stdout)}
	if quick {
		r.sampling = sampling{time.Millisecond, 3}
	}
	var err error
	if r.filter, err = regexp.Compile(filter); err != nil {
		return err
	}
	defer r.out.Flush()
	if err := r.protovalidate(dir); err != nil {
		return err
	}
	return r.cel(filepath.Join(dir, "cel.tsv"))
}

// bench measures fn as the benchmark name of the implementation impl, which checks check, and
// gives its median time.
func (r *runner) bench(name, impl, check string, fn func()) float64 {
	return r.benchOver(name, impl, check, 0, fn)
}

// benchOver is bench, with the times less a baseline's, which noise can make negative.
func (r *runner) benchOver(name, impl, check string, baseline float64, fn func()) float64 {
	if !r.filter.MatchString(name) {
		return 0
	}
	fmt.Fprintf(os.Stderr, "%s (%s)\n", name, impl)
	median, fastest := measure(fn, r.sampling)
	fmt.Fprintf(r.out, "%s\t%s\t%.1f\t%.1f\t%s\n", name, impl, max(0, median-baseline), max(0, fastest-baseline), check)
	r.out.Flush()
	return median
}

// The sink of benchmarked functions' results, so that they are not optimized away.
var sink any

// measure gives the median and fastest of a sampling's times per call of fn, in nanoseconds, with
// each sample running fn as many times as fill its time.
func measure(fn func(), s sampling) (median, fastest float64) {
	iterations := 1
	for {
		elapsed := timeIterations(fn, iterations)
		if elapsed >= s.sample/4 {
			iterations = max(1, int(float64(iterations)*float64(s.sample)/float64(elapsed)))
			break
		}
		iterations *= 2
	}
	perCall := make([]float64, s.samples)
	for i := range perCall {
		perCall[i] = float64(timeIterations(fn, iterations).Nanoseconds()) / float64(iterations)
	}
	return medianAndMin(perCall)
}

func timeIterations(fn func(), n int) time.Duration {
	start := time.Now()
	for range n {
		fn()
	}
	return time.Since(start)
}

func medianAndMin(xs []float64) (float64, float64) {
	sorted := slices.Sorted(slices.Values(xs))
	n := len(sorted)
	if n%2 == 1 {
		return sorted[n/2], sorted[0]
	}
	return (sorted[n/2-1] + sorted[n/2]) / 2, sorted[0]
}

// protovalidate benchmarks making a validator, compiling each message type's rules, and
// validating each case: decoded, as Go validates messages ("go"), from its encoding, as Swift
// validates them ("go-decode"), and decoded with the standard rules evaluated as CEL, as Swift
// evaluates them, rather than natively ("go-cel"). protovalidate-go compiles a type's rules as a
// validator is made with it, or first sees it: compiling is making a validator with the type,
// less making one without.
func (r *runner) protovalidate(dir string) error {
	lines, err := readLines(filepath.Join(dir, "cases.tsv"))
	if err != nil {
		return err
	}
	newValidator := func() { sink, _ = protovalidate.New() }
	newTime := r.bench("new", "go", "ok", newValidator)

	validator, err := protovalidate.New()
	if err != nil {
		return err
	}
	celValidator, err := protovalidate.New(protovalidate.WithDisableNativeRules())
	if err != nil {
		return err
	}
	compiled := map[string]bool{}
	for _, line := range lines {
		name, typeName, validity, ok := split3(line)
		if !ok {
			return fmt.Errorf("cases.tsv: malformed line %q", line)
		}
		messageType, err := protoregistry.GlobalTypes.FindMessageByName(protoreflect.FullName(typeName))
		if err != nil {
			return err
		}
		if !compiled[typeName] {
			compiled[typeName] = true
			descriptor := messageType.Descriptor()
			if newTime == 0 && r.filter.MatchString("compile/"+typeName) {
				newTime, _ = measure(newValidator, r.sampling)
			}
			r.benchOver("compile/"+typeName, "go", "ok", newTime, func() {
				sink, _ = protovalidate.New(protovalidate.WithMessageDescriptors(descriptor))
			})
		}

		encoded, err := os.ReadFile(filepath.Join(dir, name+".binpb"))
		if err != nil {
			return err
		}
		message := messageType.New().Interface()
		if err := proto.Unmarshal(encoded, message); err != nil {
			return err
		}
		check, err := validationCheck(validator.Validate(message))
		if err != nil {
			return fmt.Errorf("%s: %w", name, err)
		}
		if (check == "ok") != (validity == "valid") {
			return fmt.Errorf("%s: expected it to be %s, got %s", name, validity, check)
		}
		celCheck, err := validationCheck(celValidator.Validate(message))
		if err != nil {
			return fmt.Errorf("%s: %w", name, err)
		}
		r.bench("validate/"+name, "go", check, func() { sink = validator.Validate(message) })
		r.bench("validate/"+name, "go-decode", check, func() {
			m := messageType.New().Interface()
			if err := proto.Unmarshal(encoded, m); err != nil {
				panic(err)
			}
			sink = validator.Validate(m)
		})
		r.bench("validate/"+name, "go-cel", celCheck, func() { sink = celValidator.Validate(message) })
	}
	return nil
}

// validationCheck is "ok" for a valid message, and "violations=N" for one with N violations.
func validationCheck(err error) (string, error) {
	var validationErr *protovalidate.ValidationError
	switch {
	case err == nil:
		return "ok", nil
	case errors.As(err, &validationErr):
		return fmt.Sprintf("violations=%d", len(validationErr.Violations)), nil
	default:
		return "", err
	}
}

// cel benchmarks compiling (parsing, checking and planning) and evaluating the expressions of
// cel.tsv.
func (r *runner) cel(path string) error {
	lines, err := readLines(path)
	if err != nil {
		return err
	}
	env, err := cel.NewEnv(
		cel.Variable("name", cel.StringType),
		cel.Variable("email", cel.StringType),
		cel.Variable("age", cel.IntType),
		cel.Variable("score", cel.DoubleType),
		cel.Variable("tags", cel.ListType(cel.StringType)),
		cel.Variable("scores", cel.MapType(cel.StringType, cel.IntType)),
	)
	if err != nil {
		return err
	}
	activation, err := interpreter.NewActivation(map[string]any{
		"name":  types.String("alice-example"),
		"email": types.String("alice@example.com"),
		"age":   types.Int(42),
		"score": types.Double(87.5),
		"tags":  types.NewStringList(types.DefaultTypeAdapter, []string{"a", "b", "c", "d", "e"}),
		"scores": types.NewRefValMap(types.DefaultTypeAdapter, map[ref.Val]ref.Val{
			types.String("math"):    types.Int(90),
			types.String("art"):     types.Int(75),
			types.String("history"): types.Int(82),
		}),
	})
	if err != nil {
		return err
	}
	compile := func(expression string) (cel.Program, error) {
		ast, issues := env.Compile(expression)
		if issues.Err() != nil {
			return nil, issues.Err()
		}
		return env.Program(ast)
	}
	for _, line := range lines {
		name, expression, ok := strings.Cut(line, "\t")
		if !ok {
			return fmt.Errorf("cel.tsv: malformed line %q", line)
		}
		program, err := compile(expression)
		if err != nil {
			return fmt.Errorf("%s: %w", name, err)
		}
		result, _, err := program.Eval(activation)
		if err != nil {
			return fmt.Errorf("%s: %w", name, err)
		}
		var check string
		switch value := result.Value().(type) {
		case string:
			check = strconv.Quote(value)
		default:
			check = fmt.Sprint(value)
		}
		r.bench("cel_compile/"+name, "go", "ok", func() { sink, _ = compile(expression) })
		r.bench("cel_eval/"+name, "go", check, func() { sink, _, _ = program.Eval(activation) })
	}
	return nil
}

// readLines gives a file's lines, but for empty ones and comments.
func readLines(path string) ([]string, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	var lines []string
	for line := range strings.SplitSeq(string(data), "\n") {
		if line != "" && !strings.HasPrefix(line, "#") {
			lines = append(lines, line)
		}
	}
	return lines, nil
}

func split3(line string) (string, string, string, bool) {
	fields := strings.Split(line, "\t")
	if len(fields) != 3 {
		return "", "", "", false
	}
	return fields[0], fields[1], fields[2], true
}
