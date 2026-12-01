package backtest

import (
	"math/big"

	"github.com/brevis-network/brevis-sdk/sdk"
	"github.com/ethereum/go-ethereum/common"
	"github.com/ethereum/go-ethereum/crypto"
)

// Point is one v4 Swap log of the pool.
type Point struct {
	TxHash    common.Hash
	BlockNum  uint64
	LogPos    uint
	Amount1   *big.Int // signed
	SqrtPrice *big.Int
	Liquidity *big.Int
}

// Params are the circuit inputs.
type Params struct {
	PoolManager                   common.Address
	PoolID                        common.Hash
	MinK, MaxK, MaxRebalances     *big.Int
	FeePips, Notional, K, T, Salt *big.Int
}

// Result mirrors the circuit outputs.
type Result struct {
	Commitment, SeriesHash, MandateHash common.Hash
	Rebalances                          uint32
	AlphaBps                            int64
	MaxDrawdownBps                      uint16
	Points                              uint32
}

var (
	bQ96 = new(big.Int).Lsh(big.NewInt(1), 96)
	bE4  = big.NewInt(10_000)
	bE6  = big.NewInt(1_000_000)
)

func div(a, b *big.Int) *big.Int {
	if b.Sign() == 0 {
		b = big.NewInt(1)
	}
	return new(big.Int).Quo(a, b)
}
func mulDiv(a, b, c *big.Int) *big.Int { return div(new(big.Int).Mul(a, b), c) }
func sub(a, b *big.Int) *big.Int       { return new(big.Int).Sub(a, b) }
func add(a, b *big.Int) *big.Int       { return new(big.Int).Add(a, b) }

func value(l, sa, sb, s *big.Int) *big.Int {
	sc := s
	if s.Cmp(sa) < 0 {
		sc = sa
	} else if sb.Cmp(s) < 0 {
		sc = sb
	}
	a1 := mulDiv(l, sub(sc, sa), bQ96)
	a0 := mulDiv(mulDiv(l, bQ96, sc), sub(sb, sc), sb)
	return add(a1, mulDiv(mulDiv(a0, s, bQ96), s, bQ96))
}

func liquidity(v, s, sa, sb *big.Int) *big.Int {
	den := sub(sub(new(big.Int).Mul(big.NewInt(2), s), sa), mulDiv(s, s, sb))
	return mulDiv(v, bQ96, den)
}

func word(v *big.Int) []byte { return common.LeftPadBytes(v.Bytes(), 32) }

// Run replays the strategy exactly as the circuit does.
func Run(p Params, pts []Point) Result {
	s0 := pts[0].SqrtPrice
	centre := s0
	sa := mulDiv(centre, bQ96, p.K)
	sb := mulDiv(centre, p.K, bQ96)
	l := liquidity(p.Notional, centre, sa, sb)
	x0 := mulDiv(mulDiv(l, bQ96, s0), sub(sb, s0), sb)
	y0 := mulDiv(l, sub(s0, sa), bQ96)
	fees, peak, maxDd := big.NewInt(0), new(big.Int).Set(bE4), big.NewInt(0)
	var rebal uint32
	var lastV, lastH *big.Int
	for _, pt := range pts {
		s := pt.SqrtPrice
		upper := mulDiv(centre, p.T, bQ96)
		lower := mulDiv(centre, bQ96, p.T)
		if upper.Cmp(s) < 0 || s.Cmp(lower) < 0 {
			v := value(l, sa, sb, s)
			v = sub(v, mulDiv(v, p.FeePips, new(big.Int).Mul(big.NewInt(2), bE6)))
			centre = s
			sa = mulDiv(s, bQ96, p.K)
			sb = mulDiv(s, p.K, bQ96)
			l = liquidity(v, s, sa, sb)
			rebal++
		}
		if s.Cmp(sa) >= 0 && sb.Cmp(s) >= 0 {
			a1 := new(big.Int).Abs(pt.Amount1)
			fees = add(fees, mulDiv(mulDiv(a1, p.FeePips, bE6), l, add(l, pt.Liquidity)))
		}
		val := add(value(l, sa, sb, s), fees)
		hodl := add(mulDiv(mulDiv(x0, s, bQ96), s, bQ96), y0)
		ratio := mulDiv(val, bE4, hodl)
		if ratio.Cmp(peak) > 0 {
			peak = ratio
		}
		dd := mulDiv(sub(peak, ratio), bE4, peak)
		if dd.Cmp(maxDd) > 0 {
			maxDd = dd
		}
		lastV, lastH = val, hodl
	}
	diff := sub(lastV, lastH)
	mag := mulDiv(new(big.Int).Abs(diff), bE4, lastH).Int64()
	if diff.Sign() < 0 {
		mag = -mag
	}
	return Result{
		Commitment:  common.BytesToHash(crypto.Keccak256(word(p.K), word(p.T), word(p.Salt))),
		SeriesHash:  common.BytesToHash(crypto.Keccak256(p.PoolID.Bytes(), word(new(big.Int).SetUint64(pts[0].BlockNum)), word(new(big.Int).SetUint64(pts[len(pts)-1].BlockNum)))),
		MandateHash: common.BytesToHash(crypto.Keccak256(word(p.MinK), word(p.MaxK), word(p.MaxRebalances), word(p.FeePips), word(p.Notional))),
		Rebalances:  rebal, AlphaBps: mag, MaxDrawdownBps: uint16(maxDd.Uint64()), Points: uint32(len(pts)),
	}
}

func limbs(h common.Hash) []*big.Int {
	b := h.Bytes()
	return []*big.Int{new(big.Int).SetBytes(b[1:]), new(big.Int).SetBytes(b[:1])}
}

// Expected returns the outputs in the circuit's limb order.
func (r Result) Expected() []*big.Int {
	out := append(limbs(r.Commitment), limbs(r.SeriesHash)...)
	out = append(out, limbs(r.MandateHash)...)
	return append(out, big.NewInt(int64(r.Rebalances)), new(big.Int).SetUint64(uint64(r.AlphaBps)),
		big.NewInt(int64(r.MaxDrawdownBps)), big.NewInt(int64(r.Points)))
}

// Packed is the 114-byte output BacktestVerifier decodes.
func (r Result) Packed() []byte {
	out := append(append(append([]byte{}, r.Commitment.Bytes()...), r.SeriesHash.Bytes()...), r.MandateHash.Bytes()...)
	out = append(out, be(uint64(r.Rebalances), 4)...)
	out = append(out, be(uint64(r.AlphaBps), 8)...)
	out = append(out, be(uint64(r.MaxDrawdownBps), 2)...)
	return append(out, be(uint64(r.Points), 4)...)
}

func be(v uint64, n int) []byte {
	b := make([]byte, n)
	for i := n - 1; i >= 0; i-- {
		b[i] = byte(v)
		v >>= 8
	}
	return b
}

// Receipts builds the Brevis receipt queries for the swap points.
func Receipts(pm common.Address, poolID common.Hash, pts []Point) []sdk.ReceiptData {
	ev := common.BytesToHash(eventIDBytes)
	out := make([]sdk.ReceiptData, len(pts))
	for i, p := range pts {
		a1 := new(big.Int).Set(p.Amount1)
		if a1.Sign() < 0 {
			a1.Add(a1, new(big.Int).Lsh(big.NewInt(1), 256))
		}
		out[i] = sdk.ReceiptData{
			TxHash: p.TxHash, BlockNum: new(big.Int).SetUint64(p.BlockNum),
			Fields: []sdk.LogFieldData{
				{Contract: pm, EventID: ev, LogPos: p.LogPos, IsTopic: true, FieldIndex: 1, Value: poolID},
				{Contract: pm, EventID: ev, LogPos: p.LogPos, IsTopic: false, FieldIndex: 1, Value: common.BigToHash(a1)},
				{Contract: pm, EventID: ev, LogPos: p.LogPos, IsTopic: false, FieldIndex: 2, Value: common.BigToHash(p.SqrtPrice)},
				{Contract: pm, EventID: ev, LogPos: p.LogPos, IsTopic: false, FieldIndex: 3, Value: common.BigToHash(p.Liquidity)},
			},
		}
	}
	return out
}

// Assignment converts params into a circuit assignment.
func (p Params) Assignment() *AppCircuit {
	return &AppCircuit{
		PoolManager: sdk.ConstUint248(p.PoolManager), PoolID: sdk.ConstFromBigEndianBytes(p.PoolID.Bytes()),
		MinK: sdk.ConstUint248(p.MinK), MaxK: sdk.ConstUint248(p.MaxK), MaxRebalances: sdk.ConstUint248(p.MaxRebalances),
		FeePips: sdk.ConstUint248(p.FeePips), Notional: sdk.ConstUint248(p.Notional),
		K: sdk.ConstUint248(p.K), T: sdk.ConstUint248(p.T), Salt: sdk.ConstUint248(p.Salt),
	}
}

// KFromTicks converts a half-width in ticks to the sqrt-price multiplier (Q96): sqrt(1.0001^ticks).
func KFromTicks(halfWidthTicks int) *big.Int {
	f := new(big.Float).SetPrec(256).SetFloat64(1)
	base := new(big.Float).SetPrec(256).SetFloat64(1.0001)
	for i := 0; i < halfWidthTicks; i++ {
		f.Mul(f, base)
	}
	f.Sqrt(f)
	f.Mul(f, new(big.Float).SetInt(bQ96))
	k, _ := f.Int(nil)
	return k
}
