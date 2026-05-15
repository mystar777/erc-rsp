// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {RSPPassportRegistry} from "./RSPPassportRegistry.sol";

/// @title InvoiceRSPPassport
/// @notice Opinionated ERC-RSP-Lite profile for invoice financing pools.
contract InvoiceRSPPassport is RSPPassportRegistry {
    bytes32 public constant OBLIGATION_REPAYMENT = keccak256("REPAYMENT");
    bytes32 public constant METRIC_AMOUNT_DUE = keccak256("AMOUNT_DUE");
    bytes32 public constant METRIC_AMOUNT_PAID = keccak256("AMOUNT_PAID");
    bytes32 public constant METRIC_DAYS_PAST_DUE = keccak256("DAYS_PAST_DUE");
    bytes32 public constant METRIC_VERIFICATION_STATUS = keccak256("VERIFICATION_STATUS");
    bytes32 public constant COVENANT_INVOICE_CURRENT = keccak256("INVOICE_CURRENT");

    enum VerificationStatus {
        Unknown,
        Pending,
        Verified,
        Rejected,
        Disputed
    }

    struct InvoiceRecord {
        bytes32 debtorIdHash;
        uint256 amountDue;
        uint64 dueDate;
        uint64 gracePeriodEnd;
        address paymentAsset;
        bytes32 obligationId;
        VerificationStatus verificationStatus;
    }

    event InvoiceRegistered(
        bytes32 indexed assetId,
        bytes32 indexed debtorIdHash,
        bytes32 indexed obligationId,
        uint256 amountDue,
        uint64 dueDate
    );
    event InvoiceVerificationUpdated(bytes32 indexed assetId, VerificationStatus status, bytes32 evidenceHash);

    error InvoiceNotFound(bytes32 assetId);
    error InvalidInvoiceTerms();

    mapping(bytes32 assetId => InvoiceRecord invoice) private _invoices;

    constructor(address admin) RSPPassportRegistry(admin) {}

    function registerInvoice(
        AssetRef calldata ref,
        bytes32 debtorIdHash,
        uint256 amountDue,
        uint64 dueDate,
        uint64 gracePeriodEnd,
        address paymentAsset,
        bytes32 evidenceHash
    ) external onlyRole(GOVERNANCE_ROLE) returns (bytes32 assetId) {
        if (debtorIdHash == bytes32(0) || amountDue == 0 || dueDate == 0 || gracePeriodEnd < dueDate) {
            revert InvalidInvoiceTerms();
        }

        assetId = keccak256(
            abi.encode("ERC-RSP-INVOICE", block.chainid, ref.tokenContract, ref.tokenId, ref.lotId, debtorIdHash, amountDue, dueDate)
        );
        bytes32 obligationId = keccak256(abi.encode(assetId, OBLIGATION_REPAYMENT));

        _registerAsset(assetId, ref, evidenceHash);
        _invoices[assetId] = InvoiceRecord({
            debtorIdHash: debtorIdHash,
            amountDue: amountDue,
            dueDate: dueDate,
            gracePeriodEnd: gracePeriodEnd,
            paymentAsset: paymentAsset,
            obligationId: obligationId,
            verificationStatus: VerificationStatus.Pending
        });

        _scheduleObligation(
            assetId,
            Obligation({
                obligationId: obligationId,
                obligationType: OBLIGATION_REPAYMENT,
                dueDate: dueDate,
                gracePeriodEnd: gracePeriodEnd,
                paymentAsset: paymentAsset,
                amountDue: amountDue,
                waterfallId: bytes32(0)
            })
        );
        _setNextObligation(assetId, OBLIGATION_REPAYMENT, obligationId);
        _setAssetState(assetId, AssetState.Active, bytes32(0));
        _setCovenantStatus(assetId, COVENANT_INVOICE_CURRENT, CovenantStatus.Watchlist, bytes32(0), evidenceHash);

        _reportInvoiceMetrics(assetId, amountDue, 0, 0, VerificationStatus.Pending, evidenceHash);

        emit InvoiceRegistered(assetId, debtorIdHash, obligationId, amountDue, dueDate);
    }

    function updateInvoiceVerification(bytes32 assetId, VerificationStatus status, bytes32 evidenceHash)
        external
        onlyAuthorizedAttester
    {
        InvoiceRecord storage invoice = _invoiceOrRevert(assetId);
        invoice.verificationStatus = status;

        CovenantStatus covenant = status == VerificationStatus.Verified
            ? CovenantStatus.Compliant
            : status == VerificationStatus.Pending
                ? CovenantStatus.Watchlist
                : CovenantStatus.Breached;

        _setCovenantStatus(assetId, COVENANT_INVOICE_CURRENT, covenant, bytes32(0), evidenceHash);
        _reportMetric(
            assetId,
            METRIC_VERIFICATION_STATUS,
            _metric(int256(uint256(status)), 0, uint64(block.timestamp), invoice.gracePeriodEnd, evidenceHash),
            msg.sender
        );

        emit InvoiceVerificationUpdated(assetId, status, evidenceHash);
    }

    function recordInvoicePayment(bytes32 assetId, uint256 amount, bytes32 evidenceHash)
        external
        onlyAuthorizedAttester
    {
        InvoiceRecord memory invoice = _invoiceOrRevert(assetId);
        _recordCashflow(assetId, invoice.obligationId, invoice.paymentAsset, amount, evidenceHash);

        uint256 paid = _paidAmount(assetId, invoice.obligationId);
        uint256 remaining = unpaidAmount(assetId, invoice.obligationId);

        _reportMetric(
            assetId,
            METRIC_AMOUNT_PAID,
            _metric(int256(paid), 0, uint64(block.timestamp), invoice.gracePeriodEnd, evidenceHash),
            msg.sender
        );

        if (remaining == 0) {
            _setAssetState(assetId, AssetState.Redeemed, bytes32(0));
            _setCovenantStatus(assetId, COVENANT_INVOICE_CURRENT, CovenantStatus.Cured, bytes32(0), evidenceHash);
        }
    }

    function refreshInvoiceAging(bytes32 assetId, bytes32 evidenceHash) external onlyAuthorizedAttester returns (uint256 daysPastDue) {
        InvoiceRecord memory invoice = _invoiceOrRevert(assetId);
        daysPastDue = currentDaysPastDue(assetId);

        _reportMetric(
            assetId,
            METRIC_DAYS_PAST_DUE,
            _metric(int256(daysPastDue), 0, uint64(block.timestamp), uint64(block.timestamp + 1 days), evidenceHash),
            msg.sender
        );

        if (daysPastDue > 0 && unpaidAmount(assetId, invoice.obligationId) > 0) {
            AssetState newState = block.timestamp > invoice.gracePeriodEnd ? AssetState.Delinquent : AssetState.GracePeriod;
            CovenantStatus covenant =
                block.timestamp > invoice.gracePeriodEnd ? CovenantStatus.Breached : CovenantStatus.Watchlist;

            _setAssetState(assetId, newState, bytes32(0));
            _setCovenantStatus(assetId, COVENANT_INVOICE_CURRENT, covenant, bytes32(0), evidenceHash);
        }
    }

    function invoiceRecord(bytes32 assetId) external view returns (InvoiceRecord memory) {
        return _invoiceOrRevert(assetId);
    }

    function currentDaysPastDue(bytes32 assetId) public view returns (uint256) {
        InvoiceRecord memory invoice = _invoiceOrRevert(assetId);
        if (block.timestamp <= invoice.dueDate) {
            return 0;
        }
        return (block.timestamp - invoice.dueDate) / 1 days;
    }

    function _invoiceOrRevert(bytes32 assetId) private view returns (InvoiceRecord storage invoice) {
        invoice = _invoices[assetId];
        if (invoice.obligationId == bytes32(0)) {
            revert InvoiceNotFound(assetId);
        }
    }

    function _reportInvoiceMetrics(
        bytes32 assetId,
        uint256 amountDue,
        uint256 amountPaid,
        uint256 daysPastDue,
        VerificationStatus verificationStatus,
        bytes32 evidenceHash
    ) private {
        uint64 nowTs = uint64(block.timestamp);
        InvoiceRecord memory invoice = _invoiceOrRevert(assetId);

        _reportMetric(assetId, METRIC_AMOUNT_DUE, _metric(int256(amountDue), 0, nowTs, invoice.gracePeriodEnd, evidenceHash), msg.sender);
        _reportMetric(assetId, METRIC_AMOUNT_PAID, _metric(int256(amountPaid), 0, nowTs, invoice.gracePeriodEnd, evidenceHash), msg.sender);
        _reportMetric(
            assetId,
            METRIC_DAYS_PAST_DUE,
            _metric(int256(daysPastDue), 0, nowTs, uint64(block.timestamp + 1 days), evidenceHash),
            msg.sender
        );
        _reportMetric(
            assetId,
            METRIC_VERIFICATION_STATUS,
            _metric(int256(uint256(verificationStatus)), 0, nowTs, invoice.gracePeriodEnd, evidenceHash),
            msg.sender
        );
    }

    function _metric(
        int256 value,
        uint8 decimals,
        uint64 observedAt,
        uint64 validUntil,
        bytes32 evidenceHash
    ) private pure returns (Metric memory) {
        return Metric({
            value: value,
            decimals: decimals,
            observedAt: observedAt,
            validUntil: validUntil,
            attester: address(0),
            evidenceHash: evidenceHash
        });
    }
}
