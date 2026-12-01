// Package backtest is the Brevis app circuit for private ZK backtests (PRD release 4): a curator proves how a
// range strategy would have performed on a pool's real swap history without revealing the strategy.
//
// Public data: Uniswap v4 PoolManager `Swap` events of one pool (amount1, sqrtPriceX96, pool liquidity), proven by
// Brevis. Private inputs: the strategy (range half-width K and rebalance trigger T, both multipliers on the sqrt
// price in Q96, and a salt). The mandate's bounds (min/max K, rebalance budget), the pool fee and the notional are
// public inputs bound into `mandateHash`.
//
// The circuit replays the strategy: a position [c/K, c·K] (sqrt-price space) of notional V0 opened at the first
// price, re-centred whenever the price leaves [c/T, c·T] (paying the pool fee on half the value as swap cost), and
// earning its liquidity share of the pool fee on every in-range swap. It compares the result with holding the
// initial amounts and outputs what contracts/src/brevis/BacktestVerifier.sol decodes:
//
//	strategyCommitment = keccak(K, T, salt) | seriesHash = keccak(poolId, fromBlock, toBlock)
//	| mandateHash = keccak(minK, maxK, maxRebalances, feePips, notional) | rebalances u32 | alphaBps int64
//	| maxDrawdownBps u16 (of strategy / HODL) | points u32
package backtest

import (
	"math/big"

	"github.com/brevis-network/brevis-sdk/sdk"
	"github.com/ethereum/go-ethereum/crypto"
)

const MaxPoints = 32

var eventIDBytes = crypto.Keccak256([]byte("Swap(bytes32,address,int128,int128,uint160,uint128,int24,uint24)"))

// EventSwap is topics[0] of the v4 PoolManager Swap event.
var EventSwap = sdk.ParseEventID(eventIDBytes)

const (
	FieldPoolID    = 0 // topic 1
	FieldAmount1   = 1 // data 1
	FieldSqrtPrice = 2 // data 2
	FieldLiquidity = 3 // data 3
)

type AppCircuit struct {
	// public (bound by the output hashes)
	PoolManager   sdk.Uint248
	PoolID        sdk.Bytes32
	MinK, MaxK    sdk.Uint248 // mandate width bounds as sqrt-price multipliers (Q96)
	MaxRebalances sdk.Uint248
	FeePips       sdk.Uint248
	Notional      sdk.Uint248 // V0 in token1 units
	// private strategy
	K, T, Salt sdk.Uint248
}

var _ sdk.AppCircuit = &AppCircuit{}

func (c *AppCircuit) Allocate() (int, int, int) { return MaxPoints, 0, 0 }

var (
	q96   = sdk.ConstUint248(new(big.Int).Lsh(big.NewInt(1), 96))
	two64 = sdk.ConstUint248(new(big.Int).Lsh(big.NewInt(1), 64))
	e6    = sdk.ConstUint248(1_000_000)
	e4    = sdk.ConstUint248(10_000)
	one   = sdk.ConstUint248(1)
	zero  = sdk.ConstUint248(0)
	two   = sdk.ConstUint248(2)
	three = sdk.ConstUint248(3)
)

type ops struct {
	api *sdk.CircuitAPI
	u   *sdk.Uint248API
}

func (o ops) div(a, b sdk.Uint248) sdk.Uint248 {
	q, _ := o.u.Div(a, o.u.Select(o.u.IsZero(b), one, b))
	return q
}
func (o ops) mulDiv(a, b, c sdk.Uint248) sdk.Uint248 { return o.div(o.u.Mul(a, b), c) }
func (o ops) max(a, b sdk.Uint248) sdk.Uint248       { return o.u.Select(o.u.IsLessThan(a, b), b, a) }

// value of a position with liquidity l on [sa, sb] at sqrt price s, in token1 units
func (o ops) value(l, sa, sb, s sdk.Uint248) sdk.Uint248 {
	u := o.u
	sc := u.Select(u.IsLessThan(s, sa), sa, u.Select(u.IsLessThan(sb, s), sb, s))
	a1 := o.mulDiv(l, u.Sub(sc, sa), q96)
	a0 := o.mulDiv(o.mulDiv(l, q96, sc), u.Sub(sb, sc), sb)
	return u.Add(a1, o.mulDiv(o.mulDiv(a0, s, q96), s, q96))
}

// liquidity giving value v at the range centre s
func (o ops) liquidity(v, s, sa, sb sdk.Uint248) sdk.Uint248 {
	u := o.u
	den := u.Sub(u.Sub(u.Mul(two, s), sa), o.mulDiv(s, s, sb))
	return o.mulDiv(v, q96, den)
}

type circuitResult struct {
	Commitment, SeriesHash, MandateHash sdk.Bytes32
	Rebalances, AlphaU64, MaxDd, Points sdk.Uint248
}

func (c *AppCircuit) Compute(api *sdk.CircuitAPI, in sdk.DataInput) circuitResult {
	u := api.Uint248
	o := ops{api, u}
	raw := in.Receipts.Raw
	tog := func(i int) sdk.Uint248 { return sdk.Uint248{Val: in.Receipts.Toggles[i]} }

	// the strategy must sit inside the mandate
	u.AssertIsLessOrEqual(c.MinK, c.K)
	u.AssertIsLessOrEqual(c.K, c.MaxK)
	u.AssertIsEqual(u.IsLessThan(q96, c.T), one)
	u.AssertIsLessOrEqual(c.T, c.K)
	u.AssertIsEqual(tog(0), one)
	u.AssertIsEqual(tog(1), one)

	s0 := api.ToUint248(raw[0].Fields[FieldSqrtPrice].Value)
	centre := s0
	sa := o.mulDiv(centre, q96, c.K)
	sb := o.mulDiv(centre, c.K, q96)
	l := o.liquidity(c.Notional, centre, sa, sb)
	// HODL basket = the opening position's amounts
	x0 := o.mulDiv(o.mulDiv(l, q96, s0), u.Sub(sb, s0), sb)
	y0 := o.mulDiv(l, u.Sub(s0, sa), q96)

	fees, rebal, points, maxDd := zero, zero, zero, zero
	peak := e4
	lastV, lastH := c.Notional, c.Notional
	fromBlock := api.ToUint248(raw[0].BlockNum)
	toBlock := fromBlock
	var prevBlock sdk.Uint248

	for i := 0; i < len(raw); i++ {
		r := raw[i]
		t := tog(i)
		f := r.Fields
		ok := u.And(
			u.IsEqual(f[FieldPoolID].Contract, c.PoolManager), u.IsEqual(f[FieldAmount1].Contract, c.PoolManager),
			u.IsEqual(f[FieldSqrtPrice].Contract, c.PoolManager), u.IsEqual(f[FieldLiquidity].Contract, c.PoolManager),
			u.IsEqual(f[FieldPoolID].EventID, EventSwap), u.IsEqual(f[FieldAmount1].EventID, EventSwap),
			u.IsEqual(f[FieldSqrtPrice].EventID, EventSwap), u.IsEqual(f[FieldLiquidity].EventID, EventSwap),
			f[FieldPoolID].IsTopic, u.IsEqual(f[FieldPoolID].Index, one),
			u.IsZero(f[FieldAmount1].IsTopic), u.IsEqual(f[FieldAmount1].Index, one),
			u.IsZero(f[FieldSqrtPrice].IsTopic), u.IsEqual(f[FieldSqrtPrice].Index, two),
			u.IsZero(f[FieldLiquidity].IsTopic), u.IsEqual(f[FieldLiquidity].Index, three),
			api.Bytes32.IsEqual(f[FieldPoolID].Value, c.PoolID),
		)
		u.AssertIsEqual(u.Select(t, ok, one), one)
		block := api.ToUint248(r.BlockNum)
		if i > 0 {
			u.AssertIsLessOrEqual(t, tog(i-1))
			u.AssertIsEqual(u.Select(t, u.IsLessThan(prevBlock, block), one), one)
		}
		prevBlock = block

		s := api.ToUint248(f[FieldSqrtPrice].Value)
		a1 := api.Int248.ABS(api.ToInt248(f[FieldAmount1].Value))
		poolL := api.ToUint248(f[FieldLiquidity].Value)

		// re-centre when the price leaves [c/T, c·T]
		upper := o.mulDiv(centre, c.T, q96)
		lower := o.mulDiv(centre, q96, c.T)
		trig := u.Or(u.IsLessThan(upper, s), u.IsLessThan(s, lower))
		doR := u.And(t, trig)
		v := o.value(l, sa, sb, s)
		vAfter := u.Sub(v, o.mulDiv(v, c.FeePips, u.Mul(two, e6)))
		nsa := o.mulDiv(s, q96, c.K)
		nsb := o.mulDiv(s, c.K, q96)
		nl := o.liquidity(vAfter, s, nsa, nsb)
		centre = u.Select(doR, s, centre)
		sa = u.Select(doR, nsa, sa)
		sb = u.Select(doR, nsb, sb)
		l = u.Select(doR, nl, l)
		rebal = u.Add(rebal, doR)

		// fee share on in-range swaps
		inRange := u.And(t, u.Not(u.IsLessThan(s, sa)), u.Not(u.IsLessThan(sb, s)))
		share := o.mulDiv(o.mulDiv(a1, c.FeePips, e6), l, u.Add(l, poolL))
		fees = u.Add(fees, u.Select(inRange, share, zero))

		val := u.Add(o.value(l, sa, sb, s), fees)
		hodl := u.Add(o.mulDiv(o.mulDiv(x0, s, q96), s, q96), y0)
		ratio := o.mulDiv(val, e4, hodl)
		nextPeak := o.max(peak, ratio)
		dd := o.mulDiv(u.Sub(nextPeak, ratio), e4, nextPeak)
		maxDd = u.Select(t, o.max(maxDd, dd), maxDd)
		peak = u.Select(t, nextPeak, peak)
		lastV = u.Select(t, val, lastV)
		lastH = u.Select(t, hodl, lastH)
		toBlock = u.Select(t, block, toBlock)
		points = u.Add(points, t)
	}
	u.AssertIsLessOrEqual(rebal, c.MaxRebalances)

	up := u.Not(u.IsLessThan(lastV, lastH))
	diff := u.Select(up, u.Sub(lastV, lastH), u.Sub(lastH, lastV))
	mag := o.mulDiv(diff, e4, lastH)
	alpha := u.Select(u.Or(up, u.IsZero(mag)), mag, u.Sub(two64, mag))

	b := api.ToBytes32
	commitment := api.Keccak256([]sdk.Bytes32{b(c.K), b(c.T), b(c.Salt)}, []int32{256, 256, 256})
	series := api.Keccak256([]sdk.Bytes32{c.PoolID, b(fromBlock), b(toBlock)}, []int32{256, 256, 256})
	mandate := api.Keccak256(
		[]sdk.Bytes32{b(c.MinK), b(c.MaxK), b(c.MaxRebalances), b(c.FeePips), b(c.Notional)},
		[]int32{256, 256, 256, 256, 256},
	)
	return circuitResult{commitment, series, mandate, rebal, alpha, maxDd, points}
}

func (c *AppCircuit) Define(api *sdk.CircuitAPI, in sdk.DataInput) error {
	r := c.Compute(api, in)
	api.OutputBytes32(r.Commitment)
	api.OutputBytes32(r.SeriesHash)
	api.OutputBytes32(r.MandateHash)
	api.OutputUint(32, r.Rebalances)
	api.OutputUint(64, r.AlphaU64)
	api.OutputUint(16, r.MaxDd)
	api.OutputUint(32, r.Points)
	return nil
}

// Outputs returns the outputs as Uint248 limbs (hashes as low/high limbs) for local constraint checks.
func (c *AppCircuit) Outputs(api *sdk.CircuitAPI, in sdk.DataInput) []sdk.Uint248 {
	r := c.Compute(api, in)
	limbs := func(b sdk.Bytes32) []sdk.Uint248 {
		return []sdk.Uint248{{Val: b.Val[0]}, {Val: b.Val[1]}}
	}
	out := append(limbs(r.Commitment), limbs(r.SeriesHash)...)
	out = append(out, limbs(r.MandateHash)...)
	return append(out, r.Rebalances, r.AlphaU64, r.MaxDd, r.Points)
}
