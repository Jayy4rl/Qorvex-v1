// Package harness checks a Brevis app circuit's constraints locally with gnark's test engine.
//
// The full Brevis pipeline (receipt proofs + aggregation) runs on Brevis' gateway, which this harness does not
// need: it builds the circuit's DataInput from receipts (sdk mock receipts, stage 1 of input building, no network)
// and solves the app circuit's own constraints plus equality with the expected outputs.
package harness

import (
	"math/big"

	"github.com/brevis-network/brevis-sdk/sdk"
	"github.com/consensys/gnark-crypto/ecc"
	"github.com/consensys/gnark/frontend"
	"github.com/consensys/gnark/test"
)

// Computer is an app circuit that exposes its computed outputs as Uint248 values (in output order).
type Computer interface {
	sdk.AppCircuit
	Outputs(api *sdk.CircuitAPI, in sdk.DataInput) []sdk.Uint248
}

type wrapper struct {
	In       sdk.DataInput
	App      Computer
	Expected []frontend.Variable `gnark:",public"`
}

func (w *wrapper) Define(g frontend.API) error {
	api := sdk.NewCircuitAPI(g)
	outs := w.App.Outputs(api, w.In)
	for i, o := range outs {
		g.AssertIsEqual(o.Val, w.Expected[i])
	}
	return nil
}

// BuildInput turns receipts into the circuit's DataInput without contacting Brevis.
func BuildInput(app sdk.AppCircuit, receipts []sdk.ReceiptData) (sdk.DataInput, error) {
	b := sdk.NewBrevisAppWithDigestsSetOnly(nil, nil, nil, "0", "0", "0", "0", "0", "0", "0")
	for _, r := range receipts {
		b.AddMockReceipt(r)
	}
	in, err := b.BuildCircuitInputStage1(app)
	if err != nil {
		return sdk.DataInput{}, err
	}
	return in.DataInput, nil
}

// Solve returns nil when the circuit is satisfiable with the given input and expected outputs.
func Solve(shape, assign Computer, in sdk.DataInput, expected []*big.Int) error {
	exp := make([]frontend.Variable, len(expected))
	shapeExp := make([]frontend.Variable, len(expected))
	for i, e := range expected {
		exp[i] = e
		shapeExp[i] = 0
	}
	c := &wrapper{In: in, App: shape, Expected: shapeExp}
	a := &wrapper{In: in, App: assign, Expected: exp}
	return test.IsSolved(c, a, ecc.BN254.ScalarField())
}
