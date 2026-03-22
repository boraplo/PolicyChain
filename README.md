# PolicyChain

An on-chain insurance policy ledger built in Clarity for the Stacks blockchain. PolicyChain provides a single, tamper-proof record for every insurance policy: coverage terms, premium payment history, and the full lifecycle of any claims — from submission through adjudication to payout.

---

## Table of Contents

- [Overview](#overview)
- [Features](#features)
- [Architecture](#architecture)
  - [Roles](#roles)
  - [Policy Lifecycle](#policy-lifecycle)
  - [Claim Lifecycle](#claim-lifecycle)
- [Contract Reference](#contract-reference)
  - [Constants and Error Codes](#constants-and-error-codes)
  - [Admin Functions](#admin-functions)
  - [Policy Management Functions](#policy-management-functions)
  - [Claims Management Functions](#claims-management-functions)
  - [Read-Only Query Functions](#read-only-query-functions)
- [Data Structures](#data-structures)
- [Installation](#installation)
- [Running Tests](#running-tests)
- [Deployment](#deployment)
- [Security Considerations](#security-considerations)
- [License](#license)

---

## Overview

PolicyChain replaces opaque, off-chain insurance records with a verifiable ledger that any party can audit without trusting a central intermediary. Underwriters issue policies with defined coverage limits and premium schedules. Policyholders pay premiums and file claims. Authorized adjusters approve or deny claims, and approved payouts are executed directly from the contract's STX balance.

All financial values are denominated in micro-STX (1 STX = 1,000,000 micro-STX).

---

## Features

- **Verifiable policy issuance** — Underwriters write coverage terms directly to the chain, producing an immutable record of what was agreed.
- **Premium payment tracking** — Every premium payment is logged with the payer address, amount, and block height. Overdue status is queryable at any time.
- **Claims adjudication workflow** — Claims move through a defined state machine: Pending → Approved or Denied → Paid. No claim can skip or reverse steps.
- **Coverage limit enforcement** — The contract prevents total approved payouts from exceeding the policy's stated coverage amount.
- **Permissioned underwriter roles** — The contract owner grants and revokes underwriter authority. Only authorized underwriters may issue policies and adjudicate claims.
- **Policy state transitions** — Policies can be cancelled by the underwriter, lapsed for non-payment, or expired permissionlessly once the end block has passed.
- **On-chain policy summary** — A dedicated read-only function returns a structured policy certificate suitable for verification by third parties.
- **Per-holder and per-policy indexes** — Efficient lookup of all policies owned by an address and all claims filed against a policy.

---

## Architecture

### Roles

| Role | Description |
|---|---|
| Contract Owner | The `tx-sender` at deployment time. Manages the underwriter roster and can trigger lapses and payouts. |
| Underwriter | An address granted authority by the owner. Issues policies, approves or denies claims, executes payouts, cancels policies, and marks lapses. |
| Policyholder | The insured party named on a policy. May pay premiums and file claims against their own policy. |
| Premium Payer | Any principal. Premiums may be paid by anyone on behalf of the policyholder. |

### Policy Lifecycle

```
ACTIVE --> CANCELLED  (underwriter cancels)
ACTIVE --> LAPSED     (underwriter or owner marks overdue)
ACTIVE --> EXPIRED    (permissionless once end-block passes)
```

A policy begins in `ACTIVE` status when issued. Status is final once it leaves `ACTIVE` — there is no reinstatement path.

### Claim Lifecycle

```
PENDING --> APPROVED --> PAID
PENDING --> DENIED
```

Claims are filed by the policyholder against an active policy. The underwriter then either approves (with a payout amount) or denies (with a reason). Approved claims are settled by calling `execute-payout`, which transfers STX from the contract to the claimant.

---

## Contract Reference

### Constants and Error Codes

#### Policy Status Values

| Constant | Value | Meaning |
|---|---|---|
| `STATUS-ACTIVE` | `u1` | Policy is in force and premiums are accepted |
| `STATUS-LAPSED` | `u2` | Premium payment is overdue; coverage suspended |
| `STATUS-CANCELLED` | `u3` | Underwriter has terminated the policy |
| `STATUS-EXPIRED` | `u4` | Policy period has ended naturally |

#### Claim Status Values

| Constant | Value | Meaning |
|---|---|---|
| `CLAIM-PENDING` | `u1` | Claim submitted, awaiting adjudication |
| `CLAIM-APPROVED` | `u2` | Claim approved, payout amount confirmed |
| `CLAIM-DENIED` | `u3` | Claim denied with reason |
| `CLAIM-PAID` | `u4` | Payout transferred to claimant |

#### Error Codes

| Constant | Code | Trigger Condition |
|---|---|---|
| `ERR-NOT-AUTHORIZED` | `u100` | Caller lacks the required role |
| `ERR-POLICY-NOT-FOUND` | `u101` | No policy exists with the given ID |
| `ERR-POLICY-ALREADY-EXISTS` | `u102` | Reserved for future use |
| `ERR-POLICY-NOT-ACTIVE` | `u103` | Operation requires `STATUS-ACTIVE` |
| `ERR-CLAIM-NOT-FOUND` | `u104` | No claim exists with the given ID |
| `ERR-CLAIM-ALREADY-SETTLED` | `u105` | Claim has already left `CLAIM-PENDING` |
| `ERR-INVALID-AMOUNT` | `u106` | Amount is zero or otherwise invalid |
| `ERR-INVALID-DATES` | `u107` | Block range is invalid or in the past |
| `ERR-PREMIUM-ALREADY-PAID` | `u108` | Reserved for future use |
| `ERR-NOT-POLICYHOLDER` | `u109` | Caller is not the named policyholder |
| `ERR-INVALID-STATUS` | `u110` | Status transition precondition not met |
| `ERR-COVERAGE-EXCEEDED` | `u111` | Payout would exceed remaining coverage |

---

### Admin Functions

#### `add-underwriter`

Grants underwriter authority to a principal. Only the contract owner may call this function.

| Parameter | Type | Description |
|---|---|---|
| `addr` | `principal` | The address to authorize as an underwriter |

Returns `(ok true)` on success. Returns `ERR-NOT-AUTHORIZED` if the caller is not the contract owner.

---

#### `remove-underwriter`

Revokes underwriter authority from a principal. Only the contract owner may call this function.

| Parameter | Type | Description |
|---|---|---|
| `addr` | `principal` | The address whose underwriter role is revoked |

Returns `(ok true)` on success. Returns `ERR-NOT-AUTHORIZED` if the caller is not the contract owner.

---

### Policy Management Functions

#### `issue-policy`

Issues a new insurance policy on-chain. The caller must be an authorized underwriter. The assigned policy ID is returned on success.

| Parameter | Type | Description |
|---|---|---|
| `policyholder` | `principal` | The insured party |
| `coverage-type` | `(string-ascii 64)` | Coverage category, e.g. `"auto"`, `"home"`, `"health"`, `"life"` |
| `coverage-amount` | `uint` | Maximum total payout in micro-STX |
| `premium-amount` | `uint` | Amount due per premium period in micro-STX |
| `premium-period` | `uint` | Number of Stacks blocks between required premium payments |
| `start-block` | `uint` | Block height at which coverage begins; must be >= current block |
| `end-block` | `uint` | Block height at which coverage ends; must be > `start-block` |

Returns `(ok uint)` where the `uint` is the new policy ID. Returns `ERR-NOT-AUTHORIZED`, `ERR-INVALID-AMOUNT`, or `ERR-INVALID-DATES` on failure.

---

#### `pay-premium`

Pays exactly one premium installment for a policy. The caller transfers `premium-amount` micro-STX to the contract. Anyone may call this — the policyholder, a beneficiary, or any third party.

| Parameter | Type | Description |
|---|---|---|
| `policy-id` | `uint` | The ID of the policy to pay against |

Returns `(ok true)` on success. Returns `ERR-POLICY-NOT-FOUND` or `ERR-POLICY-NOT-ACTIVE` on failure.

---

#### `cancel-policy`

Immediately cancels an active policy. Only the underwriter who issued the policy may cancel it.

| Parameter | Type | Description |
|---|---|---|
| `policy-id` | `uint` | The ID of the policy to cancel |

Returns `(ok true)` on success. Returns `ERR-NOT-AUTHORIZED` or `ERR-POLICY-NOT-ACTIVE` on failure.

---

#### `lapse-policy`

Marks a policy as lapsed due to an overdue premium. The current block height must exceed `last-premium-block + premium-period`. Callable by the policy's underwriter or the contract owner.

| Parameter | Type | Description |
|---|---|---|
| `policy-id` | `uint` | The ID of the policy to lapse |

Returns `(ok true)` on success. Returns `ERR-NOT-AUTHORIZED`, `ERR-POLICY-NOT-ACTIVE`, or `ERR-INVALID-STATUS` if the premium is not yet overdue.

---

#### `expire-policy`

Transitions an active policy to `STATUS-EXPIRED` once the current block height has reached or passed `end-block`. This is a permissionless call — anyone may invoke it as an administrative action.

| Parameter | Type | Description |
|---|---|---|
| `policy-id` | `uint` | The ID of the policy to expire |

Returns `(ok true)` on success. Returns `ERR-POLICY-NOT-ACTIVE` or `ERR-INVALID-DATES` if the end block has not yet been reached.

---

### Claims Management Functions

#### `file-claim`

Submits a new claim against an active policy. Only the named policyholder may file a claim. The claim amount must be positive and must not push total paid-out amounts above the policy coverage limit.

| Parameter | Type | Description |
|---|---|---|
| `policy-id` | `uint` | The policy against which the claim is filed |
| `claim-amount` | `uint` | Requested payout amount in micro-STX |
| `description` | `(string-ascii 256)` | Human-readable description of the loss event |

Returns `(ok uint)` where the `uint` is the new claim ID. Returns `ERR-NOT-POLICYHOLDER`, `ERR-POLICY-NOT-ACTIVE`, `ERR-INVALID-AMOUNT`, or `ERR-COVERAGE-EXCEEDED` on failure.

---

#### `approve-claim`

Approves a pending claim and records the adjuster-confirmed payout amount, which may differ from the amount requested by the claimant. The payout amount is validated against remaining coverage capacity. Only the underwriter for the associated policy may approve.

| Parameter | Type | Description |
|---|---|---|
| `claim-id` | `uint` | The ID of the claim to approve |
| `payout-amount` | `uint` | Confirmed payout in micro-STX |

Returns `(ok true)` on success. Returns `ERR-NOT-AUTHORIZED`, `ERR-CLAIM-NOT-FOUND`, `ERR-CLAIM-ALREADY-SETTLED`, `ERR-INVALID-AMOUNT`, or `ERR-COVERAGE-EXCEEDED` on failure.

---

#### `deny-claim`

Denies a pending claim and records the denial reason. Only the underwriter for the associated policy may deny.

| Parameter | Type | Description |
|---|---|---|
| `claim-id` | `uint` | The ID of the claim to deny |
| `reason` | `(string-ascii 128)` | Explanation for the denial |

Returns `(ok true)` on success. Returns `ERR-NOT-AUTHORIZED`, `ERR-CLAIM-NOT-FOUND`, or `ERR-CLAIM-ALREADY-SETTLED` on failure.

---

#### `execute-payout`

Transfers the approved payout amount from the contract's STX balance to the claimant and marks the claim as `CLAIM-PAID`. Callable by the policy's underwriter or the contract owner. The contract must hold sufficient STX to cover the payout before this function is called.

| Parameter | Type | Description |
|---|---|---|
| `claim-id` | `uint` | The ID of the approved claim to pay out |

Returns `(ok uint)` where the `uint` is the amount transferred. Returns `ERR-NOT-AUTHORIZED`, `ERR-CLAIM-NOT-FOUND`, `ERR-CLAIM-ALREADY-SETTLED`, or `ERR-INVALID-AMOUNT` on failure.

---

### Read-Only Query Functions

#### `get-policy`

Returns the full policy record for a given ID, or `none` if the policy does not exist.

| Parameter | Type | Description |
|---|---|---|
| `policy-id` | `uint` | The policy ID to look up |

---

#### `get-claim`

Returns the full claim record for a given ID, or `none` if the claim does not exist.

| Parameter | Type | Description |
|---|---|---|
| `claim-id` | `uint` | The claim ID to look up |

---

#### `get-holder-policies`

Returns the list of policy IDs associated with a given principal. Returns an empty list if the principal has no policies.

| Parameter | Type | Description |
|---|---|---|
| `holder` | `principal` | The address to query |

---

#### `get-policy-claims`

Returns the list of claim IDs filed against a given policy. Returns an empty list if no claims have been filed.

| Parameter | Type | Description |
|---|---|---|
| `policy-id` | `uint` | The policy ID to query |

---

#### `get-premium-payment`

Returns a single premium payment record for a policy, identified by its sequential payment index (zero-based). Returns `none` if the index is out of range.

| Parameter | Type | Description |
|---|---|---|
| `policy-id` | `uint` | The policy ID |
| `payment-index` | `uint` | Zero-based index of the payment record |

---

#### `get-premium-payment-count`

Returns the total number of premium payments recorded for a policy.

| Parameter | Type | Description |
|---|---|---|
| `policy-id` | `uint` | The policy ID to query |

---

#### `get-next-policy-id`

Returns the policy ID that will be assigned to the next issued policy. No parameters.

---

#### `get-next-claim-id`

Returns the claim ID that will be assigned to the next filed claim. No parameters.

---

#### `check-underwriter`

Returns `true` if the given principal is currently an authorized underwriter, `false` otherwise.

| Parameter | Type | Description |
|---|---|---|
| `addr` | `principal` | The address to check |

---

#### `get-remaining-coverage`

Returns `(ok uint)` representing the micro-STX coverage still available on a policy (coverage amount minus total paid out). Returns `ERR-POLICY-NOT-FOUND` if the policy does not exist.

| Parameter | Type | Description |
|---|---|---|
| `policy-id` | `uint` | The policy ID to query |

---

#### `is-premium-overdue`

Returns `(ok true)` if the current block height has passed the expected premium due date, `(ok false)` otherwise. Returns `ERR-POLICY-NOT-FOUND` if the policy does not exist.

| Parameter | Type | Description |
|---|---|---|
| `policy-id` | `uint` | The policy ID to check |

---

#### `get-policy-summary`

Returns a condensed policy certificate record containing the key fields most useful for third-party verification, including claim count.

| Parameter | Type | Description |
|---|---|---|
| `policy-id` | `uint` | The policy ID to summarize |

Returns `(ok { policy-id, policyholder, underwriter, coverage-type, coverage-amount, start-block, end-block, status, total-paid-in, total-paid-out, claim-count })` or `ERR-POLICY-NOT-FOUND`.

---

## Data Structures

### Policy Record

| Field | Type | Description |
|---|---|---|
| `policyholder` | `principal` | The insured address |
| `underwriter` | `principal` | The issuing underwriter |
| `coverage-type` | `(string-ascii 64)` | Category of coverage |
| `coverage-amount` | `uint` | Maximum total payout in micro-STX |
| `premium-amount` | `uint` | Per-period premium in micro-STX |
| `premium-period` | `uint` | Blocks between required premium payments |
| `start-block` | `uint` | Coverage start block |
| `end-block` | `uint` | Coverage end block |
| `status` | `uint` | Current policy status constant |
| `total-paid-in` | `uint` | Cumulative premiums received |
| `total-paid-out` | `uint` | Cumulative claims paid |
| `last-premium-block` | `uint` | Block height of most recent premium |
| `created-at` | `uint` | Block height at policy issuance |

### Claim Record

| Field | Type | Description |
|---|---|---|
| `policy-id` | `uint` | Associated policy |
| `claimant` | `principal` | Address that filed the claim |
| `claim-amount` | `uint` | Amount requested in micro-STX |
| `claimed-block` | `uint` | Block at which the claim was filed |
| `settled-block` | `uint` | Block at which adjudication occurred |
| `status` | `uint` | Current claim status constant |
| `description` | `(string-ascii 256)` | Loss description |
| `adjuster` | `(optional principal)` | Underwriter who adjudicated |
| `payout-amount` | `uint` | Confirmed payout in micro-STX |
| `denial-reason` | `(string-ascii 128)` | Populated when denied |

### Premium Payment Record

| Field | Type | Description |
|---|---|---|
| `payer` | `principal` | Address that sent the payment |
| `amount` | `uint` | Amount paid in micro-STX |
| `paid-at` | `uint` | Block height of the payment |

### Capacity Limits

| Index | Maximum Entries |
|---|---|
| Policies per holder | 20 |
| Claims per policy | 50 |

---

## Installation

### Prerequisites

- [Clarinet](https://github.com/hirosystems/clarinet) v2.0 or later
- [Node.js](https://nodejs.org/) v18 or later (for test scripts)
- [Git](https://git-scm.com/)

### Install Clarinet

On macOS using Homebrew:

```bash
brew install clarinet
```

On Linux or Windows (via Cargo):

```bash
cargo install clarinet
```

Verify the installation:

```bash
clarinet --version
```

### Clone the Repository

```bash
git clone https://github.com/your-org/policychain.git
cd policychain
```

### Initialize the Project

If starting from the contract source only, create a new Clarinet project and place the contract inside it:

```bash
clarinet new policychain
cd policychain
```

Copy `PolicyChain.clar` into the `contracts/` directory, then register it in `Clarinet.toml`:

```toml
[contracts.PolicyChain]
path = "contracts/PolicyChain.clar"
clarity_version = 3
epoch = "3.0"
```

---

## Running Tests

Open the Clarinet console to interact with the contract in a local REPL environment:

```bash
clarinet console
```

From within the console, run a basic smoke test sequence:

```clarity
;; Grant underwriter role (called as deployer / contract owner)
(contract-call? .PolicyChain add-underwriter 'ST1SJ3DTE5DN7X54YDH5D64R3BCB6A2AG2ZQ8YPD5)

;; Issue a policy (called as the underwriter)
(contract-call? .PolicyChain issue-policy
  'ST2CY5V39NHDPWSXMW9QDT3HC3GD6Q6XX4CFRK9AG
  "home"
  u50000000000
  u1000000
  u144
  u100
  u52700
)

;; Pay a premium (called as the policyholder or any principal)
(contract-call? .PolicyChain pay-premium u1)

;; File a claim (called as the policyholder)
(contract-call? .PolicyChain file-claim u1 u5000000000 "Roof damage from storm")

;; Approve the claim (called as the underwriter)
(contract-call? .PolicyChain approve-claim u1 u4500000000)

;; Execute the payout (called as the underwriter or owner)
(contract-call? .PolicyChain execute-payout u1)
```

To run an automated test suite, place Vitest or Clarinet SDK test files in the `tests/` directory and execute:

```bash
clarinet test
```

---

## Deployment

### Testnet Deployment

1. Configure your deployer account in `settings/Testnet.toml` with a funded STX address and its private key.

2. Verify the contract before deployment:

   ```bash
   clarinet check
   ```

3. Deploy to the Stacks testnet:

   ```bash
   clarinet deployments apply --testnet
   ```

4. After deployment, record the contract address. It will follow the pattern:

   ```
   <deployer-address>.PolicyChain
   ```

5. Fund the contract with STX so it can pay out approved claims. Send STX directly to the contract principal using any Stacks-compatible wallet or the Stacks CLI:

   ```bash
   stx transfer <amount-in-micro-stx> <contract-address> --testnet
   ```

6. Authorize at least one underwriter by calling `add-underwriter` from the deployer address.

### Mainnet Deployment

1. Audit the contract thoroughly before mainnet deployment. Pay particular attention to the STX balance requirement for claim payouts.

2. Configure `settings/Mainnet.toml` with your mainnet deployer credentials.

3. Deploy to mainnet:

   ```bash
   clarinet deployments apply --mainnet
   ```

4. Fund the contract with sufficient STX to cover anticipated claim payouts before authorizing any underwriters to issue policies.

5. Add authorized underwriters:

   ```bash
   stx call <contract-address> add-underwriter <underwriter-principal> --mainnet
   ```

---

## Security Considerations

- **Contract STX balance** — `execute-payout` transfers STX from the contract's own balance. The contract has no built-in mechanism to automatically top up this balance. Operators must ensure the contract holds sufficient STX to cover all approved claims before calling `execute-payout`. Underfunding will cause the transaction to fail.

- **Underwriter key security** — Underwriters have authority to issue policies, approve claims, and trigger payouts. Compromise of an underwriter private key could allow unauthorized payouts up to the coverage limit of any policy they underwrite. Treat underwriter keys with the same care as treasury keys.

- **No reinstatement** — Once a policy leaves `STATUS-ACTIVE`, it cannot return. Lapsing, cancelling, or expiring a policy is irreversible.

- **Coverage cap enforcement** — The contract enforces the coverage amount at both the `file-claim` and `approve-claim` stages, preventing any combination of claims from exceeding the policy maximum.

- **Index capacity limits** — A single holder may hold a maximum of 20 policies, and a single policy may accumulate a maximum of 50 claims. Plans that anticipate exceeding these limits require contract modification before deployment.

- **Premium period interpretation** — Premium periods are measured in Stacks block heights, not wall-clock time. Stacks block times can vary. Design premium periods with this variability in mind.

---

## License

This project is released under the MIT License. See `LICENSE` for details.