// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/// @title AggregatorV3Interface
/// @notice Minimal local declaration of Chainlink's AggregatorV3 price feed
///         interface, so this project needs no external dependencies.
/// @dev On a live network, pass the real Chainlink ETH/USD feed address to
///      the engine. In tests and local deployment, `MockPriceFeed` implements
///      this same interface.
interface AggregatorV3Interface {
    /// @notice Number of decimals in the price answer (8 for ETH/USD).
    function decimals() external view returns (uint8);

    /// @notice Description of the feed, e.g. "ETH / USD".
    function description() external view returns (string memory);

    /// @notice Feed version.
    function version() external view returns (uint256);

    /// @notice Data for a specific round.
    function getRoundData(uint80 _roundId)
        external
        view
        returns (uint80 roundId, int256 answer, uint256 startedAt, uint256 updatedAt, uint80 answeredInRound);

    /// @notice Data for the latest round. `answer` is the price scaled by
    ///         `decimals()`, and `updatedAt` is when it was last updated.
    function latestRoundData()
        external
        view
        returns (uint80 roundId, int256 answer, uint256 startedAt, uint256 updatedAt, uint80 answeredInRound);
}
