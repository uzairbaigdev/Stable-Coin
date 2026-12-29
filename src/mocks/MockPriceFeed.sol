// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { AggregatorV3Interface } from "../interfaces/AggregatorV3Interface.sol";

/// @title MockPriceFeed
/// @notice A settable Chainlink-style price feed for tests and local
///         deployment. Never use this on a live network with real funds:
///         anyone can change the price.
/// @dev Mirrors the behavior of Chainlink's `MockV3Aggregator`: answers are
///      stored per round, and `latestRoundData` returns the newest round.
contract MockPriceFeed is AggregatorV3Interface {
    uint8 public immutable override decimals;
    string public constant override description = "ETH / USD (mock)";
    uint256 public constant override version = 1;

    uint80 public latestRound;
    mapping(uint80 roundId => int256) public getAnswer;
    mapping(uint80 roundId => uint256) public getTimestamp;
    mapping(uint80 roundId => uint256) private _startedAt;

    /// @param decimals_ Price decimals (8 to match the real ETH/USD feed).
    /// @param initialAnswer Initial price, scaled by `decimals_`
    ///        (e.g. 2000e8 means $2,000 per ETH).
    constructor(uint8 decimals_, int256 initialAnswer) {
        decimals = decimals_;
        updateAnswer(initialAnswer);
    }

    /// @notice Set a new price, starting a new round at the current time.
    function updateAnswer(int256 answer) public {
        latestRound++;
        getAnswer[latestRound] = answer;
        getTimestamp[latestRound] = block.timestamp;
        _startedAt[latestRound] = block.timestamp;
    }

    /// @notice Set a round with explicit timestamps. Useful for simulating a
    ///         stale price in tests.
    function updateRoundData(uint80 roundId, int256 answer, uint256 timestamp, uint256 startedAt) public {
        latestRound = roundId;
        getAnswer[roundId] = answer;
        getTimestamp[roundId] = timestamp;
        _startedAt[roundId] = startedAt;
    }

    /// @inheritdoc AggregatorV3Interface
    function getRoundData(uint80 _roundId)
        external
        view
        override
        returns (uint80 roundId, int256 answer, uint256 startedAt, uint256 updatedAt, uint80 answeredInRound)
    {
        return (_roundId, getAnswer[_roundId], _startedAt[_roundId], getTimestamp[_roundId], _roundId);
    }

    /// @inheritdoc AggregatorV3Interface
    function latestRoundData()
        external
        view
        override
        returns (uint80 roundId, int256 answer, uint256 startedAt, uint256 updatedAt, uint80 answeredInRound)
    {
        return (latestRound, getAnswer[latestRound], _startedAt[latestRound], getTimestamp[latestRound], latestRound);
    }
}
