// Package trackrecord is the Brevis app circuit behind Qorvex's historical record import (PRD release 4).
//
// It proves a curator's epoch history from `EpochAttested` events of a PassportAttester deployment (another chain,
// an earlier deployment, or any hook writing the open passport standard), and outputs the summary that
// contracts/src/brevis/TrackRecordImporter.sol decodes:
//
//	curator (20) | fromBlock u64 | toBlock u64 | epochs u32 | avgAlphaBps int64 | maxDrawdownBps u16 | tvl u128
//
// Constraints: every receipt is an EpochAttested log of the declared source contract for the declared curator,
// epochs are consecutive (no cherry-picking inside the window) and blocks strictly increase. The alpha series is the
// passport's alpha index E (1e18): average alpha per epoch = (E_last - E_first) / E_first / (epochs - 1), and the
// drawdown is the largest fall of E from its running peak. TVL is the last epoch's TVL.
//
// Brevis receipts carry at most 4 log fields, so the vault topic is not included: if a curator ran several vaults
// on the source deployment, consecutive epoch numbers are what ties the window together.
package trackrecord

import (
	"math/big"

	"github.com/brevis-network/brevis-sdk/sdk"
	"github.com/ethereum/go-ethereum/crypto"
)

// MaxEpochs is the number of receipts the circuit is compiled for.
const MaxEpochs = 32

// EventEpochAttested is topics[0] of PassportAttester.EpochAttested.
var eventIDBytes = crypto.Keccak256(
	[]byte("EpochAttested(address,address,uint64,bytes32,(uint64,uint256,int256,uint256,uint32,uint32,uint256))"))

var EventEpochAttested = sdk.ParseEventID(eventIDBytes)

// Field layout of each receipt (topics: vault=1, curator=2, epoch=3; data words: uid=0, stats.epoch=1,
// alphaIndex=2, epochReturnBps=3, maxDrawdownBps=4, rebalanceCount=5, intentRejections=6, tvl=7).
const (
	FieldCurator = 0 // topic 2
	FieldEpoch   = 1 // topic 3
	FieldAlpha   = 2 // data 2
	FieldTvl     = 3 // data 7
)

type AppCircuit struct {
	Curator sdk.Uint248
	Source  sdk.Uint248 // PassportAttester on the source chain
}

var _ sdk.AppCircuit = &AppCircuit{}

func (c *AppCircuit) Allocate() (maxReceipts, maxSlots, maxTransactions int) {
	return MaxEpochs, 0, 0
}

// Result is the circuit's computed summary (also used by tests and the local bridge).
type Result struct {
	FromBlock, ToBlock, Epochs, AvgAlphaU64, MaxDrawdownBps, Tvl sdk.Uint248
}

var (
	bps      = sdk.ConstUint248(10_000)
	two64    = sdk.ConstUint248(new(big.Int).Lsh(big.NewInt(1), 64))
	one      = sdk.ConstUint248(1)
	zero     = sdk.ConstUint248(0)
	two      = sdk.ConstUint248(2)
	three    = sdk.ConstUint248(3)
	seven    = sdk.ConstUint248(7)
	maxU248A = func(api *sdk.CircuitAPI, a, b sdk.Uint248) sdk.Uint248 {
		return api.Uint248.Select(api.Uint248.IsLessThan(a, b), b, a)
	}
)

// Compute applies all constraints and returns the summary.
func (c *AppCircuit) Compute(api *sdk.CircuitAPI, in sdk.DataInput) Result {
	u := api.Uint248
	raw := in.Receipts.Raw
	toggles := in.Receipts.Toggles

	tog := func(i int) sdk.Uint248 { return sdk.Uint248{Val: toggles[i]} }
	// at least two epochs, toggles form a prefix
	u.AssertIsEqual(tog(0), one)
	u.AssertIsEqual(tog(1), one)

	first := api.ToUint248(raw[0].Fields[FieldAlpha].Value)
	last, peak, maxDd := first, first, zero
	fromBlock := api.ToUint248(raw[0].BlockNum)
	toBlock := fromBlock
	tvl := zero
	n := zero
	var prevEpoch, prevBlock sdk.Uint248

	for i := 0; i < len(raw); i++ {
		r := raw[i]
		t := tog(i)
		f := r.Fields
		ok := u.And(
			u.IsEqual(f[FieldCurator].Contract, c.Source),
			u.IsEqual(f[FieldEpoch].Contract, c.Source),
			u.IsEqual(f[FieldAlpha].Contract, c.Source),
			u.IsEqual(f[FieldTvl].Contract, c.Source),
			u.IsEqual(f[FieldCurator].EventID, EventEpochAttested),
			u.IsEqual(f[FieldEpoch].EventID, EventEpochAttested),
			u.IsEqual(f[FieldAlpha].EventID, EventEpochAttested),
			u.IsEqual(f[FieldTvl].EventID, EventEpochAttested),
			f[FieldCurator].IsTopic, u.IsEqual(f[FieldCurator].Index, two),
			f[FieldEpoch].IsTopic, u.IsEqual(f[FieldEpoch].Index, three),
			u.IsZero(f[FieldAlpha].IsTopic), u.IsEqual(f[FieldAlpha].Index, two),
			u.IsZero(f[FieldTvl].IsTopic), u.IsEqual(f[FieldTvl].Index, seven),
			u.IsEqual(api.ToUint248(f[FieldCurator].Value), c.Curator),
		)
		u.AssertIsEqual(u.Select(t, ok, one), one)

		epoch := api.ToUint248(f[FieldEpoch].Value)
		block := api.ToUint248(r.BlockNum)
		e := api.ToUint248(f[FieldAlpha].Value)
		if i > 0 {
			// prefix: a toggled receipt follows a toggled one
			u.AssertIsLessOrEqual(t, tog(i-1))
			consecutive := u.And(u.IsEqual(epoch, u.Add(prevEpoch, one)), u.IsLessThan(prevBlock, block))
			u.AssertIsEqual(u.Select(t, consecutive, one), one)
		}
		prevEpoch, prevBlock = epoch, block

		peakNext := maxU248A(api, peak, e)
		// drawdown of E from its running peak, in bps (E > 0 for live passports)
		dd, _ := u.Div(u.Mul(u.Sub(peakNext, e), bps), u.Select(u.IsZero(peakNext), one, peakNext))
		maxDd = u.Select(t, maxU248A(api, maxDd, dd), maxDd)
		peak = u.Select(t, peakNext, peak)
		last = u.Select(t, e, last)
		toBlock = u.Select(t, block, toBlock)
		tvl = u.Select(t, api.ToUint248(f[FieldTvl].Value), tvl)
		n = u.Add(n, t)
	}

	up := u.Not(u.IsLessThan(last, first))
	diff := u.Select(up, u.Sub(last, first), u.Sub(first, last))
	den := u.Mul(first, u.Sub(n, one))
	mag, _ := u.Div(u.Mul(diff, bps), u.Select(u.IsZero(den), one, den))
	neg := u.Sub(two64, mag)
	avg := u.Select(u.Or(up, u.IsZero(mag)), mag, neg)

	return Result{FromBlock: fromBlock, ToBlock: toBlock, Epochs: n, AvgAlphaU64: avg, MaxDrawdownBps: maxDd, Tvl: tvl}
}

func (c *AppCircuit) Define(api *sdk.CircuitAPI, in sdk.DataInput) error {
	r := c.Compute(api, in)
	api.OutputAddress(c.Curator)
	api.OutputUint(64, r.FromBlock)
	api.OutputUint(64, r.ToBlock)
	api.OutputUint(32, r.Epochs)
	api.OutputUint(64, r.AvgAlphaU64)
	api.OutputUint(16, r.MaxDrawdownBps)
	api.OutputUint(128, r.Tvl)
	return nil
}

// Outputs returns the summary values in output order (excluding the curator address).
func (c *AppCircuit) Outputs(api *sdk.CircuitAPI, in sdk.DataInput) []sdk.Uint248 {
	r := c.Compute(api, in)
	return []sdk.Uint248{r.FromBlock, r.ToBlock, r.Epochs, r.AvgAlphaU64, r.MaxDrawdownBps, r.Tvl}
}
