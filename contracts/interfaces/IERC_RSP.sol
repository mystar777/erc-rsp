// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IERC165} from "@openzeppelin/contracts/utils/introspection/IERC165.sol";

/// @title IERC_RSP
/// @notice ERC-RSP: a Real-world Asset Servicing Passport interface for RWA status,
/// metrics, cashflow obligations, received payments, covenants, and evidence.
interface IERC_RSP is IERC165 {
    enum AssetState {
        Unknown,
        Active,
        GracePeriod,
        Delinquent,
        Defaulted,
        Restructuring,
        Liquidating,
        Redeemed,
        Frozen
    }

    enum CovenantStatus {
        Unknown,
        Compliant,
        Watchlist,
        Breached,
        Cured,
        Waived
    }

    struct AssetRef {
        uint256 chainId;
        address tokenContract;
        uint256 tokenId;
        bytes32 lotId;
    }

    struct Metric {
        int256 value;
        uint8 decimals;
        uint64 observedAt;
        uint64 validUntil;
        address attester;
        bytes32 evidenceHash;
    }

    struct Obligation {
        bytes32 obligationId;
        bytes32 obligationType;
        uint64 dueDate;
        uint64 gracePeriodEnd;
        address paymentAsset;
        uint256 amountDue;
        bytes32 waterfallId;
    }

    event AssetRegistered(bytes32 indexed assetId, AssetRef assetRef);
    event AssetStateChanged(bytes32 indexed assetId, AssetState oldState, AssetState newState);
    event MetricReported(bytes32 indexed assetId, bytes32 indexed metricId, int256 value, uint64 observedAt);
    event CovenantUpdated(bytes32 indexed assetId, bytes32 indexed covenantId, CovenantStatus status);
    event CashflowReceived(bytes32 indexed assetId, bytes32 indexed obligationId, address paymentAsset, uint256 amount);
    event ObligationMissed(bytes32 indexed assetId, bytes32 indexed obligationId, uint256 unpaidAmount);
    event EvidenceSubmitted(bytes32 indexed assetId, bytes32 indexed eventId, bytes32 evidenceHash);

    function assetRef(bytes32 assetId) external view returns (AssetRef memory);

    function assetState(bytes32 assetId)
        external
        view
        returns (AssetState state, uint64 updatedAt, bytes32 reasonEventId);

    function latestMetric(bytes32 assetId, bytes32 metricId) external view returns (Metric memory);

    function nextObligation(bytes32 assetId, bytes32 obligationType) external view returns (Obligation memory);

    function unpaidAmount(bytes32 assetId, bytes32 obligationId) external view returns (uint256);

    function covenantStatus(bytes32 assetId, bytes32 covenantId)
        external
        view
        returns (CovenantStatus status, uint64 since, bytes32 triggerEventId, bytes32 evidenceHash);

    function submitServicingEvent(
        bytes32 assetId,
        bytes32 eventType,
        bytes32 payloadHash,
        bytes calldata attestation
    ) external returns (bytes32 eventId);
}
