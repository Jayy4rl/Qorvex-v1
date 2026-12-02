package trackrecord

import (
	"math/big"
	"testing"

	"github.com/ethereum/go-ethereum/common"
	"github.com/jayy4rl/qorvex-v1/circuits/internal/harness"
)

var (
	source  = common.HexToAddress("0x5A55aa0000000000000000000000000000000001")
	curator = common.HexToAddress("0xC0de000000000000000000000000000000000042")
	e18     = new(big.Int).Exp(big.NewInt(10), big.NewInt(18), nil)
)

func series(alphas ...float64) []Epoch {
	out := make([]Epoch, len(alphas))
	for i, a := range alphas {
		ai := new(big.Float).Mul(big.NewFloat(a), new(big.Float).SetInt(e18))
		v, _ := ai.Int(nil)
		out[i] = Epoch{
			TxHash: common.BigToHash(big.NewInt(int64(i + 1))), BlockNum: uint64(1000 + 43200*i), LogPos: 3,
			Epoch: uint64(7 + i), AlphaIndex: v, Tvl: big.NewInt(int64(1_000_000e6 + i*1e6)),
		}
	}
	return out
}

func solve(t *testing.T, es []Epoch, circuitCurator, receiptCurator common.Address, exp []*big.Int) (err error) {
	t.Helper()
	defer func() {
		if err != nil {
			t.Logf("circuit: %v", err)
		}
	}()
	shape := &AppCircuit{}
	in, err := harness.BuildInput(shape, Receipts(source, receiptCurator, es))
	if err != nil {
		t.Fatal(err)
	}
	assign := &AppCircuit{Curator: sdkAddr(circuitCurator), Source: sdkAddr(source)}
	shape = &AppCircuit{Curator: sdkAddr(circuitCurator), Source: sdkAddr(source)}
	return harness.Solve(shape, assign, in, exp)
}

func TestSummaryMatchesCircuit(t *testing.T) {
	es := series(1.00, 1.01, 1.005, 1.03, 0.99, 1.02)
	s := Summarize(es)
	if s.Epochs != 6 || s.MaxDrawdownBps != 388 || s.AvgAlphaBps != 40 {
		t.Fatalf("unexpected summary %+v", s)
	}
	if err := solve(t, es, curator, curator, s.Expected()); err != nil {
		t.Fatalf("circuit rejected a valid history: %v", err)
	}
	if len(s.Packed(curator)) != 66 {
		t.Fatal("packed output must be 66 bytes")
	}
}

func TestNegativeAlpha(t *testing.T) {
	es := series(1.00, 0.98, 0.97)
	s := Summarize(es)
	if s.AvgAlphaBps != -150 {
		t.Fatalf("avg %d", s.AvgAlphaBps)
	}
	if err := solve(t, es, curator, curator, s.Expected()); err != nil {
		t.Fatalf("circuit rejected a valid history: %v", err)
	}
}

func TestRejectsWrongOutput(t *testing.T) {
	es := series(1.00, 1.01, 1.02)
	s := Summarize(es)
	s.AvgAlphaBps += 50 // claim more alpha than the events show
	if err := solve(t, es, curator, curator, s.Expected()); err == nil {
		t.Fatal("inflated alpha accepted")
	}
}

func TestRejectsOtherCurator(t *testing.T) {
	es := series(1.00, 1.01, 1.02)
	other := common.HexToAddress("0xBAd0000000000000000000000000000000000001")
	if err := solve(t, es, curator, other, Summarize(es).Expected()); err == nil {
		t.Fatal("another curator's history accepted")
	}
}

func TestRejectsCherryPickedEpochs(t *testing.T) {
	es := series(1.00, 0.90, 1.05)
	picked := []Epoch{es[0], es[2]} // skip the bad epoch
	if err := solve(t, picked, curator, curator, Summarize(picked).Expected()); err == nil {
		t.Fatal("non-consecutive epochs accepted")
	}
}
