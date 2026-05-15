// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";
import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";
import {IERC_RSP} from "./interfaces/IERC_RSP.sol";

/// @title RSPPassportRegistry
/// @notice Reference implementation of ERC-RSP for RWA servicing data.
/// @dev The registry does not verify off-chain facts by itself. It standardizes
///      who reported them, when they were observed, when they expire, and what evidence hash backs them.
contract RSPPassportRegistry is IERC_RSP, AccessControl {
    bytes32 public constant GOVERNANCE_ROLE = keccak256("GOVERNANCE_ROLE");
    bytes32 public constant ATTESTER_ROLE = keccak256("ATTESTER_ROLE");
    bytes32 public constant SERVICER_ROLE = keccak256("SERVICER_ROLE");
    bytes32 public constant AUDITOR_ROLE = keccak256("AUDITOR_ROLE");
    bytes32 public constant TRUSTEE_ROLE = keccak256("TRUSTEE_ROLE");
    bytes32 public constant ORACLE_ROLE = keccak256("ORACLE_ROLE");

    struct AssetStateRecord {
        AssetState state;
        uint64 updatedAt;
        bytes32 reasonEventId;
    }

    struct CovenantRecord {
        CovenantStatus status;
        uint64 since;
        bytes32 triggerEventId;
        bytes32 evidenceHash;
    }

    struct ServicingEventRecord {
        bytes32 assetId;
        bytes32 eventType;
        bytes32 payloadHash;
        address proposer;
        uint64 submittedAt;
        uint8 approvals;
        bool finalized;
    }

    event ServicingEventSubmitted(
        bytes32 indexed assetId,
        bytes32 indexed eventId,
        bytes32 indexed eventType,
        bytes32 payloadHash,
        address proposer,
        bytes32 attestationHash
    );
    event ServicingEventApproved(bytes32 indexed eventId, address indexed attester, uint8 approvals, bool finalized);
    event RequiredEventApprovalsChanged(uint8 oldRequiredApprovals, uint8 newRequiredApprovals);
    event ObligationScheduled(bytes32 indexed assetId, bytes32 indexed obligationId, bytes32 indexed obligationType);
    event NextObligationSet(bytes32 indexed assetId, bytes32 indexed obligationType, bytes32 indexed obligationId);

    error AssetAlreadyRegistered(bytes32 assetId);
    error AssetNotRegistered(bytes32 assetId);
    error DuplicateApproval(bytes32 eventId, address attester);
    error EventNotFound(bytes32 eventId);
    error EventNotFinalized(bytes32 eventId);
    error InvalidAssetId();
    error InvalidEventApprovalThreshold();
    error InvalidMetricWindow();
    error InvalidObligation(bytes32 obligationId);
    error UnauthorizedAttester(address account);

    mapping(bytes32 assetId => bool registered) private _registeredAssets;
    mapping(bytes32 assetId => AssetRef ref) private _assetRefs;
    mapping(bytes32 assetId => AssetStateRecord stateRecord) private _assetStates;
    mapping(bytes32 assetId => mapping(bytes32 metricId => Metric metric)) private _metrics;
    mapping(bytes32 assetId => mapping(bytes32 obligationId => Obligation obligation)) private _obligations;
    mapping(bytes32 assetId => mapping(bytes32 obligationType => bytes32 obligationId)) private _nextObligations;
    mapping(bytes32 assetId => mapping(bytes32 obligationId => uint256 paidAmount)) private _paidAmounts;
    mapping(bytes32 assetId => mapping(bytes32 covenantId => CovenantRecord covenant)) private _covenants;
    mapping(bytes32 eventId => ServicingEventRecord record) private _servicingEvents;
    mapping(bytes32 eventId => mapping(address attester => bool approved)) private _eventApprovals;

    uint256 private _eventNonce;

    uint8 public requiredEventApprovals = 1;

    constructor(address admin) {
        if (admin == address(0)) {
            revert UnauthorizedAttester(address(0));
        }

        _grantRole(DEFAULT_ADMIN_ROLE, admin);
        _grantRole(GOVERNANCE_ROLE, admin);
        _grantRole(ATTESTER_ROLE, admin);
        _grantRole(SERVICER_ROLE, admin);
        _grantRole(AUDITOR_ROLE, admin);
        _grantRole(TRUSTEE_ROLE, admin);
        _grantRole(ORACLE_ROLE, admin);
    }

    modifier onlyRegisteredAsset(bytes32 assetId) {
        if (!_registeredAssets[assetId]) {
            revert AssetNotRegistered(assetId);
        }
        _;
    }

    modifier onlyAuthorizedAttester() {
        if (!hasRole(ATTESTER_ROLE, msg.sender)) {
            revert UnauthorizedAttester(msg.sender);
        }
        _;
    }

    modifier finalizedEventOrZero(bytes32 eventId) {
        if (eventId != bytes32(0) && !_servicingEvents[eventId].finalized) {
            revert EventNotFinalized(eventId);
        }
        _;
    }

    function supportsInterface(bytes4 interfaceId)
        public
        view
        override(AccessControl, IERC165)
        returns (bool)
    {
        return interfaceId == type(IERC_RSP).interfaceId || super.supportsInterface(interfaceId);
    }

    function setRequiredEventApprovals(uint8 newRequiredApprovals) external onlyRole(GOVERNANCE_ROLE) {
        if (newRequiredApprovals == 0) {
            revert InvalidEventApprovalThreshold();
        }

        uint8 oldRequiredApprovals = requiredEventApprovals;
        requiredEventApprovals = newRequiredApprovals;
        emit RequiredEventApprovalsChanged(oldRequiredApprovals, newRequiredApprovals);
    }

    function registerAsset(bytes32 assetId, AssetRef calldata ref, bytes32 evidenceHash)
        external
        onlyRole(GOVERNANCE_ROLE)
    {
        _registerAsset(assetId, ref, evidenceHash);
    }

    function _registerAsset(bytes32 assetId, AssetRef memory ref, bytes32 evidenceHash) internal {
        if (assetId == bytes32(0)) {
            revert InvalidAssetId();
        }
        if (_registeredAssets[assetId]) {
            revert AssetAlreadyRegistered(assetId);
        }

        _registeredAssets[assetId] = true;
        _assetRefs[assetId] = ref;
        _assetStates[assetId] = AssetStateRecord({
            state: AssetState.Unknown,
            updatedAt: uint64(block.timestamp),
            reasonEventId: bytes32(0)
        });

        emit AssetRegistered(assetId, ref);
        if (evidenceHash != bytes32(0)) {
            emit EvidenceSubmitted(assetId, bytes32(0), evidenceHash);
        }
    }

    function setAssetState(bytes32 assetId, AssetState newState, bytes32 reasonEventId)
        external
        onlyAuthorizedAttester
        onlyRegisteredAsset(assetId)
        finalizedEventOrZero(reasonEventId)
    {
        _setAssetState(assetId, newState, reasonEventId);
    }

    function _setAssetState(bytes32 assetId, AssetState newState, bytes32 reasonEventId) internal {
        AssetStateRecord storage record = _assetStates[assetId];
        AssetState oldState = record.state;

        record.state = newState;
        record.updatedAt = uint64(block.timestamp);
        record.reasonEventId = reasonEventId;

        emit AssetStateChanged(assetId, oldState, newState);
    }

    function reportMetric(bytes32 assetId, bytes32 metricId, Metric calldata metric)
        external
        onlyAuthorizedAttester
        onlyRegisteredAsset(assetId)
    {
        _reportMetric(assetId, metricId, metric, msg.sender);
    }

    function _reportMetric(bytes32 assetId, bytes32 metricId, Metric memory metric, address attester) internal {
        if (metric.observedAt == 0 || metric.validUntil < metric.observedAt) {
            revert InvalidMetricWindow();
        }

        _metrics[assetId][metricId] = Metric({
            value: metric.value,
            decimals: metric.decimals,
            observedAt: metric.observedAt,
            validUntil: metric.validUntil,
            attester: attester,
            evidenceHash: metric.evidenceHash
        });

        emit MetricReported(assetId, metricId, metric.value, metric.observedAt);
        if (metric.evidenceHash != bytes32(0)) {
            emit EvidenceSubmitted(assetId, metric.evidenceHash, metric.evidenceHash);
        }
    }

    function scheduleObligation(bytes32 assetId, Obligation calldata obligation)
        external
        onlyAuthorizedAttester
        onlyRegisteredAsset(assetId)
    {
        _scheduleObligation(assetId, obligation);
    }

    function _scheduleObligation(bytes32 assetId, Obligation memory obligation) internal {
        if (
            obligation.obligationId == bytes32(0) || obligation.obligationType == bytes32(0)
                || obligation.dueDate == 0 || obligation.gracePeriodEnd < obligation.dueDate
        ) {
            revert InvalidObligation(obligation.obligationId);
        }

        _obligations[assetId][obligation.obligationId] = obligation;
        emit ObligationScheduled(assetId, obligation.obligationId, obligation.obligationType);
    }

    function setNextObligation(bytes32 assetId, bytes32 obligationType, bytes32 obligationId)
        external
        onlyAuthorizedAttester
        onlyRegisteredAsset(assetId)
    {
        _setNextObligation(assetId, obligationType, obligationId);
    }

    function _setNextObligation(bytes32 assetId, bytes32 obligationType, bytes32 obligationId) internal {
        Obligation storage obligation = _obligations[assetId][obligationId];
        if (obligation.obligationId == bytes32(0) || obligation.obligationType != obligationType) {
            revert InvalidObligation(obligationId);
        }

        _nextObligations[assetId][obligationType] = obligationId;
        emit NextObligationSet(assetId, obligationType, obligationId);
    }

    function recordCashflow(bytes32 assetId, bytes32 obligationId, address paymentAsset, uint256 amount, bytes32 evidenceHash)
        external
        onlyAuthorizedAttester
        onlyRegisteredAsset(assetId)
    {
        _recordCashflow(assetId, obligationId, paymentAsset, amount, evidenceHash);
    }

    function _recordCashflow(
        bytes32 assetId,
        bytes32 obligationId,
        address paymentAsset,
        uint256 amount,
        bytes32 evidenceHash
    ) internal {
        Obligation storage obligation = _obligations[assetId][obligationId];
        if (obligation.obligationId == bytes32(0) || obligation.paymentAsset != paymentAsset || amount == 0) {
            revert InvalidObligation(obligationId);
        }

        _paidAmounts[assetId][obligationId] += amount;

        emit CashflowReceived(assetId, obligationId, paymentAsset, amount);
        if (evidenceHash != bytes32(0)) {
            emit EvidenceSubmitted(assetId, obligationId, evidenceHash);
        }
    }

    function markObligationMissed(bytes32 assetId, bytes32 obligationId)
        external
        onlyAuthorizedAttester
        onlyRegisteredAsset(assetId)
    {
        uint256 remaining = unpaidAmount(assetId, obligationId);
        emit ObligationMissed(assetId, obligationId, remaining);
    }

    function setCovenantStatus(
        bytes32 assetId,
        bytes32 covenantId,
        CovenantStatus status,
        bytes32 triggerEventId,
        bytes32 evidenceHash
    )
        external
        onlyAuthorizedAttester
        onlyRegisteredAsset(assetId)
        finalizedEventOrZero(triggerEventId)
    {
        _setCovenantStatus(assetId, covenantId, status, triggerEventId, evidenceHash);
    }

    function _setCovenantStatus(
        bytes32 assetId,
        bytes32 covenantId,
        CovenantStatus status,
        bytes32 triggerEventId,
        bytes32 evidenceHash
    ) internal {
        _covenants[assetId][covenantId] = CovenantRecord({
            status: status,
            since: uint64(block.timestamp),
            triggerEventId: triggerEventId,
            evidenceHash: evidenceHash
        });

        emit CovenantUpdated(assetId, covenantId, status);
        if (evidenceHash != bytes32(0)) {
            emit EvidenceSubmitted(assetId, triggerEventId, evidenceHash);
        }
    }

    function submitServicingEvent(
        bytes32 assetId,
        bytes32 eventType,
        bytes32 payloadHash,
        bytes calldata attestation
    )
        external
        override
        onlyAuthorizedAttester
        onlyRegisteredAsset(assetId)
        returns (bytes32 eventId)
    {
        eventId = keccak256(abi.encode(block.chainid, address(this), _eventNonce++, assetId, eventType, payloadHash));
        bytes32 attestationHash = keccak256(attestation);

        ServicingEventRecord storage record = _servicingEvents[eventId];
        record.assetId = assetId;
        record.eventType = eventType;
        record.payloadHash = payloadHash;
        record.proposer = msg.sender;
        record.submittedAt = uint64(block.timestamp);

        emit ServicingEventSubmitted(assetId, eventId, eventType, payloadHash, msg.sender, attestationHash);
        emit EvidenceSubmitted(assetId, eventId, payloadHash);

        _approveServicingEvent(eventId, msg.sender);
    }

    function approveServicingEvent(bytes32 eventId) external onlyAuthorizedAttester {
        _approveServicingEvent(eventId, msg.sender);
    }

    function servicingEvent(bytes32 eventId) external view returns (ServicingEventRecord memory) {
        ServicingEventRecord memory record = _servicingEvents[eventId];
        if (record.submittedAt == 0) {
            revert EventNotFound(eventId);
        }
        return record;
    }

    function hasApprovedEvent(bytes32 eventId, address attester) external view returns (bool) {
        return _eventApprovals[eventId][attester];
    }

    function isMetricFresh(bytes32 assetId, bytes32 metricId) external view returns (bool) {
        Metric memory metric = _metrics[assetId][metricId];
        return metric.validUntil >= block.timestamp && metric.observedAt != 0;
    }

    function assetRef(bytes32 assetId) external view override onlyRegisteredAsset(assetId) returns (AssetRef memory) {
        return _assetRefs[assetId];
    }

    function assetState(bytes32 assetId)
        external
        view
        override
        onlyRegisteredAsset(assetId)
        returns (AssetState state, uint64 updatedAt, bytes32 reasonEventId)
    {
        AssetStateRecord memory record = _assetStates[assetId];
        return (record.state, record.updatedAt, record.reasonEventId);
    }

    function latestMetric(bytes32 assetId, bytes32 metricId)
        external
        view
        override
        onlyRegisteredAsset(assetId)
        returns (Metric memory)
    {
        return _metrics[assetId][metricId];
    }

    function nextObligation(bytes32 assetId, bytes32 obligationType)
        external
        view
        override
        onlyRegisteredAsset(assetId)
        returns (Obligation memory)
    {
        return _obligations[assetId][_nextObligations[assetId][obligationType]];
    }

    function unpaidAmount(bytes32 assetId, bytes32 obligationId)
        public
        view
        override
        onlyRegisteredAsset(assetId)
        returns (uint256)
    {
        Obligation memory obligation = _obligations[assetId][obligationId];
        if (obligation.amountDue <= _paidAmounts[assetId][obligationId]) {
            return 0;
        }
        return obligation.amountDue - _paidAmounts[assetId][obligationId];
    }

    function paidAmount(bytes32 assetId, bytes32 obligationId)
        external
        view
        onlyRegisteredAsset(assetId)
        returns (uint256)
    {
        return _paidAmount(assetId, obligationId);
    }

    function _paidAmount(bytes32 assetId, bytes32 obligationId) internal view returns (uint256) {
        return _paidAmounts[assetId][obligationId];
    }

    function covenantStatus(bytes32 assetId, bytes32 covenantId)
        external
        view
        override
        onlyRegisteredAsset(assetId)
        returns (CovenantStatus status, uint64 since, bytes32 triggerEventId, bytes32 evidenceHash)
    {
        CovenantRecord memory covenant = _covenants[assetId][covenantId];
        return (covenant.status, covenant.since, covenant.triggerEventId, covenant.evidenceHash);
    }

    function _approveServicingEvent(bytes32 eventId, address attester) private {
        ServicingEventRecord storage record = _servicingEvents[eventId];
        if (record.submittedAt == 0) {
            revert EventNotFound(eventId);
        }
        if (_eventApprovals[eventId][attester]) {
            revert DuplicateApproval(eventId, attester);
        }

        _eventApprovals[eventId][attester] = true;
        record.approvals += 1;

        if (record.approvals >= requiredEventApprovals) {
            record.finalized = true;
        }

        emit ServicingEventApproved(eventId, attester, record.approvals, record.finalized);
    }
}
