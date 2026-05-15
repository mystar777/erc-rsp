// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

import {IERC_RSP} from "../interfaces/IERC_RSP.sol";

/// @title RSPRiskEngine
/// @notice Stateless example adapter showing how DeFi protocols can consume ERC-RSP data.
contract RSPRiskEngine {
    uint16 public constant BPS = 10_000;

    error CovenantNotAcceptable(bytes32 covenantId, IERC_RSP.CovenantStatus status);
    error InvalidHaircut();
    error MetricNotUsable(bytes32 metricId);
    error UnsupportedAssetState(IERC_RSP.AssetState state);

    function isCollateralEligible(IERC_RSP passport, bytes32 assetId, bytes32[] calldata requiredCovenants)
        external
        view
        returns (bool)
    {
        (IERC_RSP.AssetState state,,) = passport.assetState(assetId);
        if (!_stateAcceptsCollateral(state)) {
            return false;
        }

        for (uint256 i = 0; i < requiredCovenants.length; i++) {
            (IERC_RSP.CovenantStatus status,,,) = passport.covenantStatus(assetId, requiredCovenants[i]);
            if (!_covenantAcceptsCollateral(status)) {
                return false;
            }
        }

        return true;
    }

    function collateralValue(
        IERC_RSP passport,
        bytes32 assetId,
        bytes32 navMetricId,
        bytes32[] calldata requiredCovenants,
        uint16 haircutBps
    ) external view returns (uint256 value, uint8 decimals) {
        if (haircutBps > BPS) {
            revert InvalidHaircut();
        }

        (IERC_RSP.AssetState state,,) = passport.assetState(assetId);
        if (!_stateAcceptsCollateral(state)) {
            revert UnsupportedAssetState(state);
        }

        for (uint256 i = 0; i < requiredCovenants.length; i++) {
            (IERC_RSP.CovenantStatus status,,,) = passport.covenantStatus(assetId, requiredCovenants[i]);
            if (!_covenantAcceptsCollateral(status)) {
                revert CovenantNotAcceptable(requiredCovenants[i], status);
            }
        }

        IERC_RSP.Metric memory nav = passport.latestMetric(assetId, navMetricId);
        if (nav.value <= 0 || nav.observedAt == 0 || nav.validUntil < block.timestamp) {
            revert MetricNotUsable(navMetricId);
        }

        value = (uint256(nav.value) * (BPS - haircutBps)) / BPS;
        decimals = nav.decimals;
    }

    function _stateAcceptsCollateral(IERC_RSP.AssetState state) private pure returns (bool) {
        return state == IERC_RSP.AssetState.Active || state == IERC_RSP.AssetState.GracePeriod;
    }

    function _covenantAcceptsCollateral(IERC_RSP.CovenantStatus status) private pure returns (bool) {
        return status == IERC_RSP.CovenantStatus.Compliant || status == IERC_RSP.CovenantStatus.Cured
            || status == IERC_RSP.CovenantStatus.Waived;
    }
}
