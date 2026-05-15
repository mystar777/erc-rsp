# ERC-RSP: Real-world Asset Servicing Passport

ERC-RSP is a proposed Ethereum interface for the servicing layer of tokenized real-world assets. Instead of standardizing ownership, it standardizes the data that DeFi protocols need to decide whether an RWA can remain usable as collateral: asset state, NAV freshness, cashflow obligations, received payments, covenant status, attesters, and evidence hashes.

This repository contains a reference Solidity implementation plus an invoice financing profile.

## Contracts

- `IERC_RSP`: minimal passport interface for RWA state, metrics, obligations, unpaid amounts, covenants, and servicing events.
- `RSPPassportRegistry`: role-based reference registry with attester approvals, finalized servicing events, metric validity windows, cashflow tracking, and covenant updates.
- `InvoiceRSPPassport`: ERC-RSP-Lite profile for invoice financing with debtor hash, amount due, due date, paid amount, aging, and verification status.
- `RSPRiskEngine`: stateless DeFi adapter example that reads ERC-RSP data before assigning collateral value.

## Why This Exists

ERC-20, ERC-721, ERC-3643, ERC-7943, ERC-4626, ERC-7540, and ERC-7092 cover ownership, transfer restrictions, vault flows, or fixed-income product semantics. ERC-RSP targets a different layer: whether the underlying RWA is current, serviced, covenant-compliant, and backed by fresh evidence.

For example, a lending protocol can require:

- `assetState == Active`
- `NAV.validUntil >= block.timestamp`
- `covenantStatus(LTV) != Breached`
- `unpaidAmount(next coupon) == 0`
- `attester` is an approved servicer, auditor, trustee, or oracle

## Quick Start

```bash
npm install
npm run compile
npm test
```

Deploy locally:

```bash
npx hardhat run scripts/deploy.ts
```

## Security Model

ERC-RSP does not make off-chain facts trustless. It makes those facts machine-readable and attributable.

The reference implementation includes:

- Role-separated governance and attester permissions.
- Configurable servicing-event approval threshold.
- Evidence hashes for reports, invoices, audits, statements, and off-chain attestations.
- Metric `observedAt` and `validUntil` fields for staleness checks.
- Covenant statuses that DeFi protocols can consume without parsing legal documents.

Production deployments should add operational policies around attester onboarding, challenge windows, slashing or bonding, private data-room access, emergency governance, and external audits.

## Invoice RSP-Lite MVP

`InvoiceRSPPassport` narrows the standard to invoice financing:

- `debtorIdHash`
- `amountDue`
- `dueDate`
- `amountPaid`
- `daysPastDue`
- `verificationStatus`
- `evidenceHash`

This is enough for a vault or lending adapter to accept only verified current invoices and reject delinquent or disputed receivables.

## License

MIT
