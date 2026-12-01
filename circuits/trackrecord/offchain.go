package trackrecord

import (
	"math/big"

	"github.com/brevis-network/brevis-sdk/sdk"
	"github.com/ethereum/go-ethereum/common"
)

// Epoch is one EpochAttested log as read from the source chain.
type Epoch struct {
	TxHash     common.Hash
	BlockNum   uint64
	LogPos     uint
	Epoch      uint64
	AlphaIndex *big.Int // 1e18
	Tvl        *big.Int
}

// Summary mirrors the circuit output.
type Summary struct {
	FromBlock, ToBlock uint64
	Epochs             uint32
	AvgAlphaBps        int64
	MaxDrawdownBps     uint16
	Tvl                *big.Int
}

// Summarize computes what the circuit outputs for a window of consecutive epochs.
func Summarize(es []Epoch) Summary {
	first, last := es[0].AlphaIndex, es[len(es)-1].AlphaIndex
	peak := new(big.Int).Set(first)
	maxDd := big.NewInt(0)
	for _, e := range es {
		if e.AlphaIndex.Cmp(peak) > 0 {
			peak.Set(e.AlphaIndex)
		}
		dd := new(big.Int).Sub(peak, e.AlphaIndex)
		dd.Mul(dd, big.NewInt(10_000)).Quo(dd, peak)
		if dd.Cmp(maxDd) > 0 {
			maxDd = dd
		}
	}
	diff := new(big.Int).Sub(last, first)
	mag := new(big.Int).Abs(diff)
	mag.Mul(mag, big.NewInt(10_000)).Quo(mag, new(big.Int).Mul(first, big.NewInt(int64(len(es)-1))))
	avg := mag.Int64()
	if diff.Sign() < 0 {
		avg = -avg
	}
	return Summary{
		FromBlock: es[0].BlockNum, ToBlock: es[len(es)-1].BlockNum, Epochs: uint32(len(es)),
		AvgAlphaBps: avg, MaxDrawdownBps: uint16(maxDd.Uint64()), Tvl: es[len(es)-1].Tvl,
	}
}

// Expected returns the summary as the circuit's Uint248 outputs (int64 as two's complement).
func (s Summary) Expected() []*big.Int {
	avg := new(big.Int).SetUint64(uint64(s.AvgAlphaBps))
	return []*big.Int{
		new(big.Int).SetUint64(s.FromBlock), new(big.Int).SetUint64(s.ToBlock), big.NewInt(int64(s.Epochs)),
		avg, big.NewInt(int64(s.MaxDrawdownBps)), s.Tvl,
	}
}

// Packed is the byte string the circuit outputs (what TrackRecordImporter.decodeOutput reads).
func (s Summary) Packed(curator common.Address) []byte {
	out := make([]byte, 0, 66)
	out = append(out, curator.Bytes()...)
	out = append(out, u(s.FromBlock, 8)...)
	out = append(out, u(s.ToBlock, 8)...)
	out = append(out, u(uint64(s.Epochs), 4)...)
	out = append(out, u(uint64(s.AvgAlphaBps), 8)...)
	out = append(out, u(uint64(s.MaxDrawdownBps), 2)...)
	return append(out, common.LeftPadBytes(s.Tvl.Bytes(), 16)...)
}

func u(v uint64, n int) []byte {
	b := make([]byte, n)
	for i := n - 1; i >= 0; i-- {
		b[i] = byte(v)
		v >>= 8
	}
	return b
}

// Receipts builds the Brevis receipt queries for the epochs (field order as in the circuit).
func Receipts(source, curator common.Address, es []Epoch) []sdk.ReceiptData {
	eventID := common.BytesToHash(eventIDBytes)
	out := make([]sdk.ReceiptData, len(es))
	for i, e := range es {
		out[i] = sdk.ReceiptData{
			TxHash:   e.TxHash,
			BlockNum: new(big.Int).SetUint64(e.BlockNum),
			Fields: []sdk.LogFieldData{
				{Contract: source, EventID: eventID, LogPos: e.LogPos, IsTopic: true, FieldIndex: 2, Value: common.BytesToHash(curator.Bytes())},
				{Contract: source, EventID: eventID, LogPos: e.LogPos, IsTopic: true, FieldIndex: 3, Value: common.BigToHash(new(big.Int).SetUint64(e.Epoch))},
				{Contract: source, EventID: eventID, LogPos: e.LogPos, IsTopic: false, FieldIndex: 2, Value: common.BigToHash(e.AlphaIndex)},
				{Contract: source, EventID: eventID, LogPos: e.LogPos, IsTopic: false, FieldIndex: 7, Value: common.BigToHash(e.Tvl)},
			},
		}
	}
	return out
}
