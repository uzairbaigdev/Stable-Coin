// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/// @title StableCoin
/// @author Uzair Baig
/// @notice "Saylani Dollar" (sUSD): an ERC-20 stablecoin targeting a $1 peg,
///         backed by ETH collateral locked in `StableCoinEngine`.
/// @dev The token itself is deliberately simple. Only the engine may mint or
///      burn, and the engine only does so against over-collateralized ETH
///      positions. The owner sets the engine exactly once after deployment;
///      after that, nobody — not even the owner — can create unbacked sUSD.
contract StableCoin {
    string public constant name = "Saylani Dollar";
    string public constant symbol = "sUSD";
    uint8 public constant decimals = 18;
    uint256 public totalSupply;

    /// @notice Deployer. Its only power is setting the engine once.
    address public owner;

    /// @notice The `StableCoinEngine` allowed to mint and burn. Set once.
    address public engine;

    mapping(address account => uint256) public balanceOf;
    mapping(address account => mapping(address spender => uint256)) public allowance;

    event Transfer(address indexed from, address indexed to, uint256 value);
    event Approval(address indexed owner, address indexed spender, uint256 value);
    event EngineSet(address indexed engine);

    error NotOwner();
    error NotEngine();
    error EngineAlreadySet();
    error ZeroAddress();
    error ZeroAmount();
    error InsufficientBalance();
    error InsufficientAllowance();

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    modifier onlyEngine() {
        if (msg.sender != engine) revert NotEngine();
        _;
    }

    constructor() {
        owner = msg.sender;
    }

    /// @notice Point the token at its engine. Callable once, by the owner,
    ///         immediately after deploying both contracts.
    /// @param engine_ Address of the `StableCoinEngine`.
    function setEngine(address engine_) external onlyOwner {
        if (engine != address(0)) revert EngineAlreadySet();
        if (engine_ == address(0)) revert ZeroAddress();
        engine = engine_;
        emit EngineSet(engine_);
    }

    /// @notice Mint new sUSD. Only the engine, only against collateral.
    function mint(address to, uint256 amount) external onlyEngine {
        if (to == address(0)) revert ZeroAddress();
        if (amount == 0) revert ZeroAmount();
        totalSupply += amount;
        balanceOf[to] += amount;
        emit Transfer(address(0), to, amount);
    }

    /// @notice Burn sUSD held by the engine itself. Only the engine.
    /// @dev The engine first pulls sUSD from a user with `transferFrom`
    ///      (repayment or liquidation), then burns it here, so the amount
    ///      burned always matches debt actually repaid.
    function burn(uint256 amount) external onlyEngine {
        if (amount == 0) revert ZeroAmount();
        if (balanceOf[msg.sender] < amount) revert InsufficientBalance();
        balanceOf[msg.sender] -= amount;
        totalSupply -= amount;
        emit Transfer(msg.sender, address(0), amount);
    }

    // ---------------------------------------------------------------------
    // ERC-20
    // ---------------------------------------------------------------------

    function transfer(address to, uint256 amount) external returns (bool) {
        _transfer(msg.sender, to, amount);
        return true;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        if (spender == address(0)) revert ZeroAddress();
        allowance[msg.sender][spender] = amount;
        emit Approval(msg.sender, spender, amount);
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        uint256 allowed = allowance[from][msg.sender];
        if (allowed != type(uint256).max) {
            if (allowed < amount) revert InsufficientAllowance();
            allowance[from][msg.sender] = allowed - amount;
        }
        _transfer(from, to, amount);
        return true;
    }

    function _transfer(address from, address to, uint256 amount) internal {
        if (to == address(0)) revert ZeroAddress();
        if (balanceOf[from] < amount) revert InsufficientBalance();
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        emit Transfer(from, to, amount);
    }
}
