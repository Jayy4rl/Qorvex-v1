// Command bridge is the local Brevis bridge for Qorvex's release-4 Brevis apps.
//
// On Base, Brevis' gateway proves the receipts the app circuit consumes and its BrevisRequest contract verifies the
// aggregated proof before calling the app's brevisCallback. That gateway is a hosted service, so locally this command
// plays BrevisRequest: it reads the real logs from the chain, builds the circuit input from them, checks the app
// circuit's constraints with gnark's test engine (the outputs must satisfy the circuit), and only then calls
// brevisCallback(vkHash, output) from the account configured as brevisRequest in the local deployment.
//
//	bridge import   -deployment ../contracts/deployments/local.json -curator 0x…
//	bridge backtest -deployment ../contracts/deployments/local.json -k-ticks 600 -t-ticks 300 -salt 42
//
// Output: one JSON line describing the result and the transaction hash.
package main

import (
	"context"
	"crypto/ecdsa"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"math/big"
	"os"
	"strings"
	"time"

	"github.com/ethereum/go-ethereum"
	"github.com/ethereum/go-ethereum/accounts/abi"
	"github.com/ethereum/go-ethereum/common"
	"github.com/ethereum/go-ethereum/core/types"
	"github.com/ethereum/go-ethereum/crypto"
	"github.com/ethereum/go-ethereum/ethclient"

	"github.com/jayy4rl/qorvex-v1/circuits/backtest"
	"github.com/jayy4rl/qorvex-v1/circuits/internal/harness"
	"github.com/jayy4rl/qorvex-v1/circuits/trackrecord"
)

// anvil account #7 (the local deployment's brevisRequest)
const defaultBridgeKey = "4bbbf85ce3377467afe5d46f804f221813b2bb87f24d81f60f1fcdbf7cbf4356"

var callbackABI, _ = abi.JSON(strings.NewReader(`[{"type":"function","name":"brevisCallback","inputs":[{"name":"_appVkHash","type":"bytes32"},{"name":"_appCircuitOutput","type":"bytes"}],"outputs":[]}]`))

type deployment map[string]any

func (d deployment) addr(k string) common.Address {
	s, _ := d[k].(string)
	return common.HexToAddress(s)
}

func (d deployment) hash(k string) common.Hash {
	s, _ := d[k].(string)
	return common.HexToHash(s)
}

func fail(err error) {
	out, _ := json.Marshal(map[string]any{"ok": false, "error": err.Error()})
	fmt.Println(string(out))
	os.Exit(1)
}

func main() {
	if len(os.Args) < 2 {
		fail(errors.New("usage: bridge import|backtest [flags]"))
	}
	cmd := os.Args[1]
	fs := flag.NewFlagSet(cmd, flag.ExitOnError)
	rpc := fs.String("rpc", envOr("RPC_URL", "http://127.0.0.1:8545"), "RPC URL")
	depPath := fs.String("deployment", "../contracts/deployments/local.json", "deployment file")
	keyHex := fs.String("key", envOr("BREVIS_BRIDGE_KEY", defaultBridgeKey), "brevisRequest account key")
	curator := fs.String("curator", "", "curator address (import)")
	source := fs.String("source", "", "source passport (import; default legacyPassport)")
	kTicks := fs.Int("k-ticks", 600, "range half-width in ticks (backtest, private)")
	tTicks := fs.Int("t-ticks", 300, "rebalance trigger in ticks (backtest, private)")
	salt := fs.Int64("salt", 1, "commitment salt (backtest, private)")
	minTicks := fs.Int("min-ticks", 50, "mandate min half-width in ticks (backtest)")
	maxTicks := fs.Int("max-ticks", 2000, "mandate max half-width in ticks (backtest)")
	maxRebal := fs.Int64("max-rebalances", 16, "mandate rebalance budget (backtest)")
	notional := fs.String("notional", "100000000000", "notional in token1 units (backtest)")
	dryRun := fs.Bool("dry-run", false, "check constraints and print the output without submitting")
	_ = fs.Parse(os.Args[2:])

	raw, err := os.ReadFile(*depPath)
	if err != nil {
		fail(err)
	}
	var dep deployment
	if err := json.Unmarshal(raw, &dep); err != nil {
		fail(err)
	}
	ctx := context.Background()
	ec, err := ethclient.Dial(*rpc)
	if err != nil {
		fail(err)
	}

	var target common.Address
	var vk common.Hash
	var output []byte
	result := map[string]any{"ok": true, "mode": cmd}

	switch cmd {
	case "import":
		if *curator == "" {
			fail(errors.New("-curator required"))
		}
		src := dep.addr("legacyPassport")
		if *source != "" {
			src = common.HexToAddress(*source)
		}
		cur := common.HexToAddress(*curator)
		epochs, err := readEpochs(ctx, ec, src, cur, startBlock(dep))
		if err != nil {
			fail(err)
		}
		if len(epochs) < 2 {
			fail(fmt.Errorf("need at least 2 consecutive epochs, found %d", len(epochs)))
		}
		s := trackrecord.Summarize(epochs)
		in, err := harness.BuildInput(&trackrecord.AppCircuit{}, trackrecord.Receipts(src, cur, epochs))
		if err != nil {
			fail(err)
		}
		a := trackrecord.NewAssignment(cur, src)
		if err := harness.Solve(trackrecord.NewAssignment(cur, src), a, in, s.Expected()); err != nil {
			fail(fmt.Errorf("circuit constraints not satisfied: %w", err))
		}
		target, vk, output = dep.addr("trackRecordImporter"), dep.hash("vkTrackRecord"), s.Packed(cur)
		result["summary"] = map[string]any{
			"curator": cur, "source": src, "fromBlock": s.FromBlock, "toBlock": s.ToBlock, "epochs": s.Epochs,
			"avgAlphaBps": s.AvgAlphaBps, "maxDrawdownBps": s.MaxDrawdownBps, "tvl": s.Tvl.String(),
		}
	case "backtest":
		pm := dep.addr("poolManager")
		poolID, err := venuePoolID(dep)
		if err != nil {
			fail(err)
		}
		pts, err := readSwaps(ctx, ec, pm, poolID, startBlock(dep))
		if err != nil {
			fail(err)
		}
		if len(pts) < 2 {
			fail(fmt.Errorf("need at least 2 swaps on the pool, found %d", len(pts)))
		}
		n, _ := new(big.Int).SetString(*notional, 10)
		p := backtest.Params{
			PoolManager: pm, PoolID: poolID,
			MinK: backtest.KFromTicks(*minTicks), MaxK: backtest.KFromTicks(*maxTicks), MaxRebalances: big.NewInt(*maxRebal),
			FeePips: big.NewInt(int64(dep["poolFee"].(float64))), Notional: n,
			K: backtest.KFromTicks(*kTicks), T: backtest.KFromTicks(*tTicks), Salt: big.NewInt(*salt),
		}
		r := backtest.Run(p, pts)
		in, err := harness.BuildInput(&backtest.AppCircuit{}, backtest.Receipts(pm, poolID, pts))
		if err != nil {
			fail(err)
		}
		if err := harness.Solve(p.Assignment(), p.Assignment(), in, r.Expected()); err != nil {
			fail(fmt.Errorf("circuit constraints not satisfied: %w", err))
		}
		target, vk, output = dep.addr("backtestVerifier"), dep.hash("vkBacktest"), r.Packed()
		result["summary"] = map[string]any{
			"strategyCommitment": r.Commitment, "seriesHash": r.SeriesHash, "mandateHash": r.MandateHash,
			"rebalances": r.Rebalances, "alphaBps": r.AlphaBps, "maxDrawdownBps": r.MaxDrawdownBps, "points": r.Points,
			"poolId": poolID, "fromBlock": pts[0].BlockNum, "toBlock": pts[len(pts)-1].BlockNum,
		}
	default:
		fail(fmt.Errorf("unknown command %q", cmd))
	}

	result["output"] = "0x" + common.Bytes2Hex(output)
	result["vkHash"] = vk
	result["constraintsChecked"] = true
	if *dryRun {
		print(result)
		return
	}
	data, err := callbackABI.Pack("brevisCallback", vk, output)
	if err != nil {
		fail(err)
	}
	tx, err := send(ctx, ec, *keyHex, target, data)
	if err != nil {
		fail(err)
	}
	result["tx"] = tx
	print(result)
}

func print(v any) {
	out, _ := json.Marshal(v)
	fmt.Println(string(out))
}

func envOr(k, d string) string {
	if v := os.Getenv(k); v != "" {
		return v
	}
	return d
}

func startBlock(dep deployment) uint64 {
	if v, ok := dep["startBlock"].(float64); ok {
		return uint64(v)
	}
	return 0
}

// filterLogs queries [from, head] in bounded chunks (public RPCs cap eth_getLogs ranges).
func filterLogs(ctx context.Context, ec *ethclient.Client, q ethereum.FilterQuery, from uint64) ([]types.Log, error) {
	head, err := ec.BlockNumber(ctx)
	if err != nil {
		return nil, err
	}
	const chunk = 2000
	var out []types.Log
	for lo := from; lo <= head; lo += chunk {
		hi := lo + chunk - 1
		if hi > head {
			hi = head
		}
		q.FromBlock = new(big.Int).SetUint64(lo)
		q.ToBlock = new(big.Int).SetUint64(hi)
		logs, err := ec.FilterLogs(ctx, q)
		if err != nil {
			return nil, err
		}
		out = append(out, logs...)
	}
	return out, nil
}

// readEpochs returns the curator's latest run of consecutive EpochAttested epochs (at most MaxEpochs).
func readEpochs(ctx context.Context, ec *ethclient.Client, src, curator common.Address, from uint64) ([]trackrecord.Epoch, error) {
	topic := crypto.Keccak256Hash([]byte("EpochAttested(address,address,uint64,bytes32,(uint64,uint256,int256,uint256,uint32,uint32,uint256))"))
	logs, err := filterLogs(ctx, ec, ethereum.FilterQuery{
		Addresses: []common.Address{src},
		Topics:    [][]common.Hash{{topic}, nil, {common.BytesToHash(curator.Bytes())}},
	}, from)
	if err != nil {
		return nil, err
	}
	var all []trackrecord.Epoch
	for _, l := range logs {
		if len(l.Data) < 8*32 {
			continue
		}
		all = append(all, trackrecord.Epoch{
			TxHash: l.TxHash, BlockNum: l.BlockNumber, LogPos: l.Index,
			Epoch:      new(big.Int).SetBytes(l.Topics[3].Bytes()).Uint64(),
			AlphaIndex: new(big.Int).SetBytes(l.Data[2*32 : 3*32]),
			Tvl:        new(big.Int).SetBytes(l.Data[7*32 : 8*32]),
		})
	}
	// keep the latest consecutive run
	end := len(all)
	start := end - 1
	for start > 0 && all[start-1].Epoch+1 == all[start].Epoch && all[start-1].BlockNum < all[start].BlockNum && end-start < trackrecord.MaxEpochs {
		start--
	}
	if start < 0 {
		return nil, nil
	}
	return all[start:end], nil
}

func venuePoolID(dep deployment) (common.Hash, error) {
	// the v4 swap venue (hookless WETH/USDC 0.05%) of the local deployment
	t0, t1 := dep.addr("token0"), dep.addr("token1")
	fee := big.NewInt(int64(dep["poolFee"].(float64)))
	spacing := big.NewInt(int64(dep["tickSpacing"].(float64)))
	enc := append(append(append(append(common.LeftPadBytes(t0.Bytes(), 32), common.LeftPadBytes(t1.Bytes(), 32)...),
		common.LeftPadBytes(fee.Bytes(), 32)...), common.LeftPadBytes(spacing.Bytes(), 32)...), make([]byte, 32)...)
	return crypto.Keccak256Hash(enc), nil
}

// readSwaps samples up to MaxPoints swaps of the pool, evenly over its history, keeping block order strict.
func readSwaps(ctx context.Context, ec *ethclient.Client, pm common.Address, poolID common.Hash, from uint64) ([]backtest.Point, error) {
	topic := crypto.Keccak256Hash([]byte("Swap(bytes32,address,int128,int128,uint160,uint128,int24,uint24)"))
	logs, err := filterLogs(ctx, ec, ethereum.FilterQuery{Addresses: []common.Address{pm}, Topics: [][]common.Hash{{topic}, {poolID}}}, from)
	if err != nil {
		return nil, err
	}
	var pts []backtest.Point
	var lastBlock uint64
	for _, l := range logs {
		if l.BlockNumber == lastBlock || len(l.Data) < 4*32 {
			continue
		}
		lastBlock = l.BlockNumber
		pts = append(pts, backtest.Point{
			TxHash: l.TxHash, BlockNum: l.BlockNumber, LogPos: l.Index,
			Amount1:   signed(l.Data[32:64]),
			SqrtPrice: new(big.Int).SetBytes(l.Data[64:96]),
			Liquidity: new(big.Int).SetBytes(l.Data[96:128]),
		})
	}
	if len(pts) <= backtest.MaxPoints {
		return pts, nil
	}
	out := make([]backtest.Point, 0, backtest.MaxPoints)
	step := float64(len(pts)-1) / float64(backtest.MaxPoints-1)
	for i := 0; i < backtest.MaxPoints; i++ {
		out = append(out, pts[int(float64(i)*step+0.5)])
	}
	return out, nil
}

func signed(b []byte) *big.Int {
	v := new(big.Int).SetBytes(b)
	if b[0]&0x80 != 0 {
		v.Sub(v, new(big.Int).Lsh(big.NewInt(1), 256))
	}
	return v
}

func send(ctx context.Context, ec *ethclient.Client, keyHex string, to common.Address, data []byte) (common.Hash, error) {
	key, err := crypto.HexToECDSA(strings.TrimPrefix(keyHex, "0x"))
	if err != nil {
		return common.Hash{}, err
	}
	from := crypto.PubkeyToAddress(*key.Public().(*ecdsa.PublicKey))
	chainID, err := ec.ChainID(ctx)
	if err != nil {
		return common.Hash{}, err
	}
	nonce, err := ec.PendingNonceAt(ctx, from)
	if err != nil {
		return common.Hash{}, err
	}
	tip, err := ec.SuggestGasTipCap(ctx)
	if err != nil {
		tip = big.NewInt(1e9)
	}
	head, err := ec.HeaderByNumber(ctx, nil)
	if err != nil {
		return common.Hash{}, err
	}
	feeCap := new(big.Int).Add(new(big.Int).Mul(head.BaseFee, big.NewInt(2)), tip)
	gas, err := ec.EstimateGas(ctx, ethereum.CallMsg{From: from, To: &to, Data: data})
	if err != nil {
		return common.Hash{}, fmt.Errorf("callback would revert: %w", err)
	}
	tx := types.NewTx(&types.DynamicFeeTx{ChainID: chainID, Nonce: nonce, GasTipCap: tip, GasFeeCap: feeCap, Gas: gas * 12 / 10, To: &to, Data: data})
	signed, err := types.SignTx(tx, types.LatestSignerForChainID(chainID), key)
	if err != nil {
		return common.Hash{}, err
	}
	if err := ec.SendTransaction(ctx, signed); err != nil {
		return common.Hash{}, err
	}
	for i := 0; i < 60; i++ {
		r, err := ec.TransactionReceipt(ctx, signed.Hash())
		if err == nil {
			if r.Status != types.ReceiptStatusSuccessful {
				return signed.Hash(), errors.New("callback reverted")
			}
			return signed.Hash(), nil
		}
		time.Sleep(500 * time.Millisecond)
	}
	return signed.Hash(), errors.New("receipt timeout")
}
