package backtest

import (
	"math"
	"math/big"
	"testing"

	"github.com/ethereum/go-ethereum/common"
	"github.com/jayy4rl/qorvex-v1/circuits/internal/harness"
)

var pm = common.HexToAddress("0x000000000004444c5dc75cB358380D2e3dE08A90")
var poolID = common.HexToHash("0x96d4b53a38337a5733179751781178a2613306063c511b78cd02684739288c0a")

// price path (USDC per WETH) with a trend and noise
func path(n int, drift float64) []Point {
	pts := make([]Point, n)
	for i := 0; i < n; i++ {
		px := 3000 * math.Exp(drift*float64(i)+0.004*math.Sin(float64(i)*1.7))
		raw := px * 1e6 / 1e18 // token1 per token0 in raw units
		sp := new(big.Float).Mul(big.NewFloat(math.Sqrt(raw)), new(big.Float).SetInt(bQ96))
		s, _ := sp.Int(nil)
		a1 := big.NewInt(int64(20_000e6 + i*1e9))
		if i%2 == 1 {
			a1.Neg(a1)
		}
		pts[i] = Point{
			TxHash: common.BigToHash(big.NewInt(int64(i + 1))), BlockNum: uint64(100 + 30*i), LogPos: 1,
			Amount1: a1, SqrtPrice: s, Liquidity: new(big.Int).Mul(big.NewInt(4), new(big.Int).Exp(big.NewInt(10), big.NewInt(16), nil)),
		}
	}
	return pts
}

func params(halfWidth, trigger int) Params {
	return Params{
		PoolManager: pm, PoolID: poolID,
		MinK: KFromTicks(50), MaxK: KFromTicks(4000), MaxRebalances: big.NewInt(10),
		FeePips: big.NewInt(500), Notional: big.NewInt(100_000e6),
		K: KFromTicks(halfWidth), T: KFromTicks(trigger), Salt: big.NewInt(0x5a17),
	}
}

func solve(t *testing.T, p Params, pts []Point, exp []*big.Int) (err error) {
	t.Helper()
	defer func() {
		if r := recover(); r != nil {
			t.Fatalf("panic: %v", r)
		}
		if err != nil {
			t.Logf("circuit: %v", err)
		}
	}()
	shape := &AppCircuit{}
	in, e := harness.BuildInput(shape, Receipts(p.PoolManager, p.PoolID, pts))
	if e != nil {
		t.Fatal(e)
	}
	return harness.Solve(p.Assignment(), p.Assignment(), in, exp)
}

func TestBacktestMatchesCircuit(t *testing.T) {
	pts := path(24, 0.003)
	p := params(600, 300)
	r := Run(p, pts)
	t.Logf("rebalances=%d alpha=%dbps maxDd=%dbps points=%d", r.Rebalances, r.AlphaBps, r.MaxDrawdownBps, r.Points)
	if r.Rebalances == 0 || r.Points != 24 {
		t.Fatalf("unexpected %+v", r)
	}
	if err := solve(t, p, pts, r.Expected()); err != nil {
		t.Fatalf("circuit rejected a valid backtest: %v", err)
	}
	if len(r.Packed()) != 114 {
		t.Fatal("packed output must be 114 bytes")
	}
}

func TestStrategyOutsideMandateRejected(t *testing.T) {
	pts := path(8, 0.001)
	p := params(5000, 300) // wider than maxK (4000 ticks)
	if err := solve(t, p, pts, Run(p, pts).Expected()); err == nil {
		t.Fatal("strategy wider than the mandate accepted")
	}
}

func TestInflatedAlphaRejected(t *testing.T) {
	pts := path(8, 0.001)
	p := params(600, 300)
	r := Run(p, pts)
	r.AlphaBps += 100
	if err := solve(t, p, pts, r.Expected()); err == nil {
		t.Fatal("inflated alpha accepted")
	}
}

func TestOtherPoolRejected(t *testing.T) {
	pts := path(8, 0.001)
	p := params(600, 300)
	r := Run(p, pts)
	p2 := p
	p2.PoolID = common.HexToHash("0x01")
	in, _ := harness.BuildInput(&AppCircuit{}, Receipts(pm, poolID, pts))
	if err := harness.Solve(p2.Assignment(), p2.Assignment(), in, r.Expected()); err == nil {
		t.Fatal("swaps from another pool accepted")
	}
}
