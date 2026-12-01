package trackrecord

import (
	"github.com/brevis-network/brevis-sdk/sdk"
	"github.com/ethereum/go-ethereum/common"
)

func sdkAddr(a common.Address) sdk.Uint248 { return sdk.ConstUint248(a) }

// NewAssignment returns the circuit assignment for a curator and source passport.
func NewAssignment(curator, source common.Address) *AppCircuit {
	return &AppCircuit{Curator: sdkAddr(curator), Source: sdkAddr(source)}
}
