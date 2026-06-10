// SPDX-License-Identifier: MIT

pragma solidity ^0.8.20;

import {DecentralizedStableCoin} from "./DecentralizedStableCoin.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {AggregatorV3Interface} from "@chainlink/contracts/src/v0.8/shared/interfaces/AggregatorV3Interface.sol";
import {OracleLib} from "./libraries/OracleLib.sol";

/**
 * @title DSCEngine
 * @author
 *
 * @notice DSC 系统的核心引擎合约，负责管理稳定币的全部核心逻辑。
 *
 * 系统设计原则是尽可能精简，并维持 1 DSC = $1 的锚定。
 * 与 MakerDAO 的 DAI 系统类似，但做了以下简化：
 * - 无治理（Governance）
 * - 无费用（Fees）
 * - 仅支持 WETH 和 WBTC 作为抵押品
 *
 * 我们的 DSC 系统必须始终保持"超额抵押"。
 * 在任何情况下，所有抵押品的总价值都必须大于所有已发行 DSC 的总价值。
 *
 * @notice 该合约基于 MakerDAO DSS（DAI）系统设计，但做了大量简化。
 */
contract DSCEngine is ReentrancyGuard {
    ///////////////////
    // Errors
    ///////////////////
    error DSCEngine__TokenAddressesAndPriceFeedAddressesAmountsDontMatch();
    error DSCEngine__NeedsMoreThanZero();
    error DSCEngine__TokenNotAllowed(address token);
    error DSCEngine__TransferFailed();
    error DSCEngine__BreaksHealthFactor(uint256 healthFactorValue);
    error DSCEngine__MintFailed();
    error DSCEngine__HealthFactorOk();
    error DSCEngine__HealthFactorNotImproved();

    ///////////////////
    // Types
    ///////////////////
    using OracleLib for AggregatorV3Interface;

    ///////////////////
    // State Variables
    ///////////////////
    DecentralizedStableCoin private immutable i_dsc;

    uint256 private constant LIQUIDATION_THRESHOLD = 50; // This means you need to be 200% over-collateralized
    uint256 private constant LIQUIDATION_BONUS = 10; // This means you get assets at a 10% discount when liquidating
    uint256 private constant LIQUIDATION_PRECISION = 100;
    uint256 private constant MIN_HEALTH_FACTOR = 1e18;
    uint256 private constant PRECISION = 1e18;
    uint256 private constant ADDITIONAL_FEED_PRECISION = 1e10;
    uint256 private constant FEED_PRECISION = 1e8;

    /// @dev Mapping of token address to price feed address
    mapping(address collateralToken => address priceFeed) private s_priceFeeds;
    /// @dev Amount of collateral deposited by user
    mapping(address user => mapping(address collateralToken => uint256 amount)) private s_collateralDeposited;
    /// @dev Amount of DSC minted by user
    mapping(address user => uint256 amount) private s_DSCMinted;
    /// @dev If we know exactly how many tokens we have, we could make this immutable!
    address[] private s_collateralTokens;

    ///////////////////
    // Events
    ///////////////////
    event CollateralDeposited(address indexed user, address indexed token, uint256 indexed amount);
    event CollateralRedeemed(address indexed redeemFrom, address indexed redeemTo, address token, uint256 amount); // if
    // redeemFrom != redeemedTo, then it was liquidated

    ///////////////////
    // Modifiers
    ///////////////////
    modifier moreThanZero(uint256 amount) {
        if (amount == 0) {
            revert DSCEngine__NeedsMoreThanZero();
        }
        _;
    }

    modifier isAllowedToken(address token) {
        if (s_priceFeeds[token] == address(0)) {
            revert DSCEngine__TokenNotAllowed(token);
        }
        _;
    }

    /**
     * @dev 构造函数，暂不执行任何初始化操作。
     */
    constructor(
        address[] memory toTokenAddresses, // 代币地址数组
        address[] memory priceFeedAddresses, // 价格预言机地址数组
        address dscAddress // DSC 代币地址
    ) {
        if (toTokenAddresses.length != priceFeedAddresses.length) {
            revert DSCEngine__TokenAddressesAndPriceFeedAddressesAmountsDontMatch();
        }
        // 初始化价格反馈源映射
        for (uint256 i = 0; i < toTokenAddresses.length; i++) {
            s_priceFeeds[toTokenAddresses[i]] = priceFeedAddresses[i];
            s_collateralTokens.push(toTokenAddresses[i]); // 把押品代币地址添加到数组中
        }
        // 初始化 DSC 代币合约接口
        i_dsc = DecentralizedStableCoin(dscAddress);
    }

    // ====================
    // 存款函数
    // ====================

    /**
     * @param tokenCollateralAddress 抵押品代币地址（WETH 或 WBTC）
     * @param amountCollateral 要存入的抵押品数量
     * @dev 仅存入抵押品
     * @notice 用户仅存入 wETH/wBTC 作为抵押品，不铸造 DSC
     */
    function depositCollateral(address tokenCollateralAddress, uint256 amountCollateral)
        public
        moreThanZero(amountCollateral)
        isAllowedToken(tokenCollateralAddress)
        nonReentrant
    {
        // 存入抵押品
        s_collateralDeposited[msg.sender][tokenCollateralAddress] += amountCollateral;
        // 触发事件，通知用户存入抵押品 事件参数：用户地址、抵押品代币地址、存入的抵押品数量
        emit CollateralDeposited(msg.sender, tokenCollateralAddress, amountCollateral);
        // 从抵押品代币合约中扣除用户存入的抵押品数量
        //把用户（msg.sender）钱包里指定数量的 wETH/wBTC 代币转入本合约（DSCEngine）。
        bool success = IERC20(tokenCollateralAddress).transferFrom(msg.sender, address(this), amountCollateral);
        if (!success) {
            revert DSCEngine__TransferFailed();
        }
    }

    /**
     * @dev 存入抵押品并铸造 DSC（一步完成）
     * @notice 用户一次性完成存入 wETH/wBTC 并铸造 DSC 的操作
     */
    function depositCollateralAndMintDsc(
        address tokenCollateralAddress,
        uint256 amountCollateral,
        uint256 amountDscToMint
    ) external {
        depositCollateral(tokenCollateralAddress, amountCollateral);
        mintDsc(amountDscToMint);
    }

    // ====================
    // 赎回函数
    // ====================

    /**
     * @dev 销毁 DSC 并赎回对应价值的抵押品（一步完成）
     * @notice 用户一次性销毁 DSC 并取回对应价值的 wETH/wBTC
     */
    function redeemCollateralForDsc(address tokenCollateralAddress, uint256 amountCollateral, uint256 amountDscToBurn)
        external
        moreThanZero(amountCollateral)
        isAllowedToken(tokenCollateralAddress)
    {
        _burnDsc(amountDscToBurn, msg.sender, msg.sender);
        _redeemCollateral(tokenCollateralAddress, amountCollateral, msg.sender, msg.sender);
        _revertIfHealthFactorIsBroken(msg.sender);
    }

    /**
     * @dev 仅赎回抵押品
     * @notice 用户仅赎回已存入的 wETH/wBTC，不涉及 DSC 销毁
     * @dev 赎回后必须保持系统仍处于超额抵押状态
     */
    function redeemCollateral(address tokenCollateralAddress, uint256 amountCollateral)
        external
        moreThanZero(amountCollateral)
        nonReentrant
        isAllowedToken(tokenCollateralAddress)
    {
        _redeemCollateral(tokenCollateralAddress, amountCollateral, msg.sender, msg.sender);
        _revertIfHealthFactorIsBroken(msg.sender);
    }

    function _redeemCollateral(address tokenCollateralAddress, uint256 amountCollateral, address from, address to)
        private
    {
        s_collateralDeposited[from][tokenCollateralAddress] -= amountCollateral;
        emit CollateralRedeemed(from, to, tokenCollateralAddress, amountCollateral);
        bool success = IERC20(tokenCollateralAddress).transfer(to, amountCollateral);
        if (!success) {
            revert DSCEngine__TransferFailed();
        }
    }

    function _burnDsc(uint256 amountDscToBurn, address onBehalfOf, address dscFrom) private {
        s_DSCMinted[onBehalfOf] -= amountDscToBurn;

        bool success = i_dsc.transferFrom(dscFrom, address(this), amountDscToBurn);
        // This conditional is hypothetically unreachable
        if (!success) {
            revert DSCEngine__TransferFailed();
        }
        i_dsc.burn(amountDscToBurn);
    }

    /**
     * @dev 铸造 DSC
     * @notice 用户铸造 DSC 代币，不存入抵押品
     */
    function mintDsc(uint256 amountDscToMint) public moreThanZero(amountDscToMint) nonReentrant {
        s_DSCMinted[msg.sender] += amountDscToMint;
        // 检查健康因子是否被破坏
        // 如果健康因子低于最低要求，抛出异常
        _revertIfHealthFactorIsBroken(msg.sender);
        // 铸造 DSC 代币
        bool minted = i_dsc.mint(msg.sender, amountDscToMint);
        if (!minted) {
            revert DSCEngine__MintFailed();
        }
    }

    /**
     * @dev 仅销毁 DSC
     * @notice 用户仅销毁持有的 DSC 代币，不赎回抵押品
     */
    function burnDsc(uint256 amount) external {
        _burnDsc(amount, msg.sender, msg.sender);
        _revertIfHealthFactorIsBroken(msg.sender); // I don't think this would ever hit...
    }

    // ====================
    // 清算函数
    // ====================

    /**
     * @dev 清算不健康的头寸
     * @notice 当用户的抵押率低于最低要求时，清算人可调用此函数
     * 清算人销毁目标用户的 DSC 并取走对应的抵押品作为奖励
     */
    function liquidate(address collateral, address user, uint256 debtToCover)
        external
        isAllowedToken(collateral)
        moreThanZero(debtToCover)
        nonReentrant
    {
        uint256 startingUserHealthFactor = _healthFactor(user);
        if (startingUserHealthFactor >= MIN_HEALTH_FACTOR) {
            revert DSCEngine__HealthFactorOk();
        }
        // If covering 100 DSC, we need to $100 of collateral
        uint256 tokenAmountFromDebtCovered = getTokenAmountFromUsd(collateral, debtToCover);
        // And give them a 10% bonus
        // So we are giving the liquidator $110 of WETH for 100 DSC
        // We should implement a feature to liquidate in the event the protocol is insolvent
        // And sweep extra amounts into a treasury
        uint256 bonusCollateral = (tokenAmountFromDebtCovered * LIQUIDATION_BONUS) / LIQUIDATION_PRECISION;
        // Burn DSC equal to debtToCover
        // Figure out how much collateral to recover based on how much burnt
        _redeemCollateral(collateral, tokenAmountFromDebtCovered + bonusCollateral, user, msg.sender);
        _burnDsc(debtToCover, user, msg.sender);

        uint256 endingUserHealthFactor = _healthFactor(user);
        // This conditional should never hit, but just in case
        if (endingUserHealthFactor <= startingUserHealthFactor) {
            revert DSCEngine__HealthFactorNotImproved();
        }
        _revertIfHealthFactorIsBroken(msg.sender);
    }

    // ====================
    // 视图函数
    // ====================

    /**
     * @dev 获取指定用户的健康因子
     * @notice 健康因子 = 抵押品总价值 / (发行 DSC 总价值 * 最低抵押率)
     * @return 当前健康因子（>1 表示健康，<1 表示可被清算）
     */
    function getHealthFactor() external pure returns (uint256) {
        return 0;
    }

    function getTokenAmountFromUsd(address token, uint256 usdAmountInWei) public view returns (uint256) {
        AggregatorV3Interface priceFeed = AggregatorV3Interface(s_priceFeeds[token]);
        (, int256 price,,,) = priceFeed.staleCheckLatestRoundData();
        // $100e18 USD Debt
        // 1 ETH = 2000 USD
        // The returned value from Chainlink will be 2000 * 1e8
        // Most USD pairs have 8 decimals, so we will just pretend they all do
        return ((usdAmountInWei * PRECISION) / (uint256(price) * ADDITIONAL_FEED_PRECISION));
    }

    /**
     * @dev 获取指定用户的账户信息
     * @notice 包括已铸造的 DSC 数量和抵押品总价值
     */
    function getAccountInformation(address user)
        public
        view
        returns (uint256 totalDscMinted, uint256 collatearValueInUsd)
    {
        totalDscMinted = s_DSCMinted[user];
        collatearValueInUsd = getAccountCollateralValue(user);
    }

    // 计算指定用户的健康因子
    function _healthFactor(address user) private view returns (uint256) {
        (uint256 totalDscMinted, uint256 collatearValueInUsd) = getAccountInformation(user);
        uint256 collateralAjustedForThreshold = (collatearValueInUsd * LIQUIDATION_THRESHOLD) / LIQUIDATION_PRECISION;
        return (collateralAjustedForThreshold * PRECISION) / totalDscMinted;
    }

    /**
     * @dev 检查指定用户的健康因子是否低于最低要求
     * @notice 如果健康因子低于最低要求，抛出异常
     */
    function _revertIfHealthFactorIsBroken(address user) internal view {
        uint256 userHealthFactor = _healthFactor(user);
        if (userHealthFactor < MIN_HEALTH_FACTOR) {
            revert DSCEngine__BreaksHealthFactor(userHealthFactor);
        }
    }

    //获取指定用户的抵押品总价值（以 18 位小数精度）。
    function getAccountCollateralValue(address user) public view returns (uint256 totalCollateralValueInUsd) {
        for (uint256 i = 0; i < s_collateralTokens.length; i++) {
            address tokenCollateralAddress = s_collateralTokens[i]; // 抵押品代币地址
            uint256 amount = s_collateralDeposited[user][tokenCollateralAddress]; // 抵押品数量
            totalCollateralValueInUsd += getUsdValue(tokenCollateralAddress, amount);
        }
        return totalCollateralValueInUsd;
    }

    //给定一个代币和数量，返回它值多少美元（以 18 位小数精度）。
    function getUsdValue(address token, uint256 amount) public view returns (uint256) {
        AggregatorV3Interface priceFeed = AggregatorV3Interface(s_priceFeeds[token]);
        (, int256 price,,,) = priceFeed.latestRoundData();
        return ((uint256(price) * ADDITIONAL_FEED_PRECISION) * amount) / PRECISION;
    }
}
