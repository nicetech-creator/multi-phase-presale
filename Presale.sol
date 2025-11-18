// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "@openzeppelin/contracts/access/Ownable.sol";
import "@openzeppelin/contracts/security/ReentrancyGuard.sol";
import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

interface ITokenvestTokenLocker {
    function lockFor(address user, uint256 amount, uint64 unlockTime) external;
}

/**
 * @dev Minimal Chainlink Aggregator interface for price feeds.
 */
interface AggregatorV3Interface {
    function decimals() external view returns (uint8);
    function latestRoundData()
        external
        view
        returns (
            uint80 roundId,
            int256 answer,
            uint256 startedAt,
            uint256 updatedAt,
            uint80 answeredInRound
        );
}

/**
 * @title PresalePhased
 * @notice 3-phase presale for TOKEN with USDT/BUSD/BNB payments.
 *         BNB -> USD conversion uses Chainlink BNB/USD feed.
 *         Bought TOKEN is locked in SimpleTokenLocker until (saleEnd + phaseLock).
 */
contract TokenvestPresale is Ownable, ReentrancyGuard {
    using SafeERC20 for IERC20;

    struct Phase {
        uint256 priceUsd1e18; // TOKEN price in 1e18-based USD
        uint256 hardCapUsd1e18; // phase max raise in 1e18-based USD
        uint256 raisedUsd1e18; // amount raised so far in 1e18-based USD
        bool active;
    }

    IERC20 public immutable Token;
    IERC20Metadata public immutable usdt;
    IERC20Metadata public immutable busd;
    ITokenvestTokenLocker public locker;

    Phase[3] public phases;
    uint8 public currentPhase; // 0,1,2

    uint256 public saleStart;
    uint256 public saleEnd; // e.g. 25 Nov 2025 (UTC)

    // Chainlink BNB/USD price feed
    AggregatorV3Interface public immutable bnbUsdFeed;

    // Lock durations per phase
    uint64[3] public phaseLockDurations;

    event TokensPurchased(
        address indexed buyer,
        uint8 phase,
        uint256 usdPaid1e18,
        uint256 TokenAmount
    );

    event PhaseAdvanced(uint8 newPhase);
    event SalePaused();
    event SaleResumed();
    event FiatTokensAllocated(
        address indexed buyer,
        uint8 phase,
        uint256 usdPaid1e18,
        uint256 TokenAmount,
        string orderId
    );
    modifier onlyWhileActive() {
        require(block.timestamp >= saleStart, "Presale: not started");
        require(block.timestamp <= saleEnd, "Presale: ended");
        require(phases[currentPhase].active, "Presale: inactive");
        _;
    }

    constructor(
        address _Token,
        address _usdt,
        address _busd,
        address _locker,
        address _bnbUsdFeed,
        uint256 _saleStart,
        uint256 _saleEnd
    ) Ownable(msg.sender) {
        require(_Token != address(0), "Presale: zero TOKEN");
        require(_usdt != address(0), "Presale: zero USDT");
        require(_busd != address(0), "Presale: zero BUSD");
        require(_locker != address(0), "Presale: zero locker");
        require(_bnbUsdFeed != address(0), "Presale: zero feed");
        require(_saleStart < _saleEnd, "Presale: bad time");

        Token = IERC20(_Token);
        usdt = IERC20Metadata(_usdt);
        busd = IERC20Metadata(_busd);
        locker = ITokenvestTokenLocker(_locker);
        bnbUsdFeed = AggregatorV3Interface(_bnbUsdFeed);
        saleStart = _saleStart;
        saleEnd = _saleEnd;

        // Default phases – can be updated via setPhase()
        phases[0] = Phase({
            priceUsd1e18: 8e14, // 0.00080 * 1e18
            hardCapUsd1e18: 15_000e18, // $15k
            raisedUsd1e18: 0,
            active: true
        });

        phases[1] = Phase({
            priceUsd1e18: 83e14, // 0.00083
            hardCapUsd1e18: 15_000e18,
            raisedUsd1e18: 0,
            active: false
        });

        phases[2] = Phase({
            priceUsd1e18: 88e14, // 0.00088
            hardCapUsd1e18: 15_000e18,
            raisedUsd1e18: 0,
            active: false
        });

        // Example lock durations (adjust as needed)
        phaseLockDurations = [
            uint64(60 days),
            uint64(90 days),
            uint64(120 days)
        ];
    }

    // --------- Admin config ---------

    function setPhase(
        uint8 idx,
        uint256 priceUsd1e18,
        uint256 hardCapUsd1e18,
        bool active
    ) external onlyOwner {
        require(idx < 3, "Presale: bad idx");
        phases[idx].priceUsd1e18 = priceUsd1e18;
        phases[idx].hardCapUsd1e18 = hardCapUsd1e18;
        phases[idx].active = active;
    }

    function setLockDurations(
        uint64 d0,
        uint64 d1,
        uint64 d2
    ) external onlyOwner {
        phaseLockDurations[0] = d0;
        phaseLockDurations[1] = d1;
        phaseLockDurations[2] = d2;
    }

    function setSaleWindow(uint256 startTs, uint256 endTs) external onlyOwner {
        require(startTs < endTs, "Presale: bad times");
        saleStart = startTs;
        saleEnd = endTs;
    }

    function setLocker(address _locker) external onlyOwner {
        require(_locker != address(0), "Presale: zero locker");
        locker = ITokenvestTokenLocker(_locker);
    }

    function pauseSale() external onlyOwner {
        phases[currentPhase].active = false;
        emit SalePaused();
    }

    function resumeSale() external onlyOwner {
        phases[currentPhase].active = true;
        emit SaleResumed();
    }

    function advancePhase() external onlyOwner {
        require(currentPhase < 2, "Presale: last phase");
        phases[currentPhase].active = false;
        currentPhase += 1;
        phases[currentPhase].active = true;
        emit PhaseAdvanced(currentPhase);
    }

    // --------- View helpers ---------

    function remainingUsdInPhase() public view returns (uint256) {
        Phase memory p = phases[currentPhase];
        if (p.raisedUsd1e18 >= p.hardCapUsd1e18) return 0;
        return p.hardCapUsd1e18 - p.raisedUsd1e18;
    }

    // Normalize ERC20 amount to 1e18 units (for USDT/BUSD)
    function _toUsd1e18(
        IERC20Metadata token,
        uint256 amount
    ) internal view returns (uint256) {
        uint8 dec = token.decimals(); // e.g. 6 or 18
        if (dec == 18) {
            return amount;
        } else if (dec < 18) {
            return amount * (10 ** (18 - dec));
        } else {
            return amount / (10 ** (dec - 18));
        }
    }

    // Chainlink: BNB/USD in 1e18 USD units
    function _getBnbUsdPrice1e18() internal view returns (uint256) {
        (, int256 answer, , , ) = bnbUsdFeed.latestRoundData();
        require(answer > 0, "Presale: invalid BNB price");

        uint8 feedDecimals = bnbUsdFeed.decimals();
        uint256 price = uint256(answer);

        if (feedDecimals == 18) {
            return price;
        } else if (feedDecimals < 18) {
            return price * (10 ** (18 - feedDecimals));
        } else {
            return price / (10 ** (feedDecimals - 18));
        }
    }

    // --------- Buy with USDT / BUSD / BNB ---------

    function buyWithUSDT(
        uint256 usdtAmount
    ) external nonReentrant onlyWhileActive {
        require(usdtAmount > 0, "Presale: zero amount");
        uint256 usdValue = _toUsd1e18(usdt, usdtAmount);
        _processPurchase(msg.sender, usdValue);

        usdt.transferFrom(msg.sender, owner(), usdtAmount);
    }

    function buyWithBUSD(
        uint256 busdAmount
    ) external nonReentrant onlyWhileActive {
        require(busdAmount > 0, "Presale: zero amount");
        uint256 usdValue = _toUsd1e18(busd, busdAmount);
        _processPurchase(msg.sender, usdValue);

        busd.transferFrom(msg.sender, owner(), busdAmount);
    }

    function buyWithBNB() external payable nonReentrant onlyWhileActive {
        require(msg.value > 0, "Presale: zero BNB");

        uint256 bnbPriceUsd1e18 = _getBnbUsdPrice1e18();
        // usd = msg.value (wei) * price / 1e18
        uint256 usdValue = (msg.value * bnbPriceUsd1e18) / 1e18;
        _processPurchase(msg.sender, usdValue);

        // Forward BNB to owner
        payable(owner()).transfer(msg.value);
    }
    /**
     * @notice Owner-only allocation for off-chain (fiat) payments.
     * @dev usdValue1e18 = fiat amount in USD * 1e18, e.g. $100 => 100e18.
     *      Uses same pricing/locking logic as on-chain buys.
     */
    function allocateFiatPurchase(
        address buyer,
        uint256 usdValue1e18,
        string calldata orderId
    ) external onlyOwner onlyWhileActive nonReentrant {
        require(buyer != address(0), "Presale: zero buyer");
        require(usdValue1e18 > 0, "Presale: zero usd");

        Phase storage p = phases[currentPhase];
        uint256 remainingUsd = remainingUsdInPhase();
        require(remainingUsd > 0, "Presale: phase full");
        require(usdValue1e18 <= remainingUsd, "Presale: over hardcap");

        // tokens = usdValue * 1e18 / priceUsd
        uint256 TokenAmount = (usdValue1e18 * 1e18) / p.priceUsd1e18;
        require(TokenAmount > 0, "Presale: too small");

        p.raisedUsd1e18 += usdValue1e18;

        uint64 unlockTime = uint64(block.timestamp  + phaseLockDurations[currentPhase]);

        Token.safeTransfer(address(locker), TokenAmount);
        locker.lockFor(buyer, TokenAmount, unlockTime);

        emit FiatTokensAllocated(
            buyer,
            currentPhase,
            usdValue1e18,
            TokenAmount,
            orderId
        );
    }
    // --------- Internal purchase logic ---------

    function _processPurchase(address buyer, uint256 usdValue1e18) internal {
        Phase storage p = phases[currentPhase];
        require(p.active, "Presale: phase inactive");
        require(usdValue1e18 > 0, "Presale: zero usd");

        uint256 remainingUsd = remainingUsdInPhase();
        require(remainingUsd > 0, "Presale: phase full");
        require(usdValue1e18 <= remainingUsd, "Presale: over hardcap");

        // tokens = usdValue * 1e18 / priceUsd
        uint256 TokenAmount = (usdValue1e18 * 1e18) / p.priceUsd1e18;
        require(TokenAmount > 0, "Presale: too small");

        p.raisedUsd1e18 += usdValue1e18;

        uint64 unlockTime = uint64(block.timestamp  + phaseLockDurations[currentPhase]);

        // Move TOKEN to locker and create lock
        Token.safeTransfer(address(locker), TokenAmount);
        locker.lockFor(buyer, TokenAmount, unlockTime);

        emit TokensPurchased(buyer, currentPhase, usdValue1e18, TokenAmount);
    }

    // --------- Owner utility ---------

    function recoverTokens(address token, uint256 amount) external onlyOwner {
        IERC20(token).safeTransfer(owner(), amount);
    }

    function recoverBNB(uint256 amount) external onlyOwner {
        payable(owner()).transfer(amount);
    }

    /**
     * @notice Returns expected TOKEN amount for a given BNB input.
     * @param amountBnb Amount of BNB in wei.
     * @return TokenOut Expected TOKEN tokens.
     * @return usdValue1e18 USD value of BNB in 1e18 units.
     * @return priceUsd1e18 Current TOKEN price (1e18 USD units).
     * @return bnbPriceUsd1e18 Chainlink BNB/USD price used (1e18).
     */
    function quoteTokenForBNB(
        uint256 amountBnb
    )
        external
        view
        returns (
            uint256 TokenOut,
            uint256 usdValue1e18,
            uint256 priceUsd1e18,
            uint256 bnbPriceUsd1e18
        )
    {
        require(amountBnb > 0, "Presale: zero BNB");

        Phase memory p = phases[currentPhase];
        require(p.active, "Presale: inactive");

        bnbPriceUsd1e18 = _getBnbUsdPrice1e18();
        usdValue1e18 = (amountBnb * bnbPriceUsd1e18) / 1e18;

        priceUsd1e18 = p.priceUsd1e18;
        TokenOut = (usdValue1e18 * 1e18) / priceUsd1e18;

        return (TokenOut, usdValue1e18, priceUsd1e18, bnbPriceUsd1e18);
    }
    /**
     * @notice Returns expected TOKEN for a given USDT amount.
     * @param usdtAmount Amount of USDT (token decimals, e.g. 6).
     */
    function quoteTokenForUSDT(
        uint256 usdtAmount
    )
        external
        view
        returns (uint256 TokenOut, uint256 usdValue1e18, uint256 priceUsd1e18)
    {
        require(usdtAmount > 0, "Presale: zero USDT");

        Phase memory p = phases[currentPhase];
        require(p.active, "Presale: inactive");

        usdValue1e18 = _toUsd1e18(usdt, usdtAmount);
        priceUsd1e18 = p.priceUsd1e18;
        TokenOut = (usdValue1e18 * 1e18) / priceUsd1e18;

        return (TokenOut, usdValue1e18, priceUsd1e18);
    }
    /**
     * @notice Returns expected TOKEN for a given BUSD amount.
     * @param busdAmount Amount of BUSD (token decimals).
     */
    function quoteTokenForBUSD(
        uint256 busdAmount
    )
        external
        view
        returns (uint256 TokenOut, uint256 usdValue1e18, uint256 priceUsd1e18)
    {
        require(busdAmount > 0, "Presale: zero BUSD");

        Phase memory p = phases[currentPhase];
        require(p.active, "Presale: inactive");

        usdValue1e18 = _toUsd1e18(busd, busdAmount);
        priceUsd1e18 = p.priceUsd1e18;
        TokenOut = (usdValue1e18 * 1e18) / priceUsd1e18;

        return (TokenOut, usdValue1e18, priceUsd1e18);
    }
    /**
     * @notice Returns TOKEN amount for a given USD value (1e18 units).
     */
    function quoteTokenForUSD(
        uint256 usdValue1e18
    ) external view returns (uint256 TokenOut, uint256 priceUsd1e18) {
        require(usdValue1e18 > 0, "Presale: zero USD");

        Phase memory p = phases[currentPhase];
        require(p.active, "Presale: inactive");

        priceUsd1e18 = p.priceUsd1e18;
        TokenOut = (usdValue1e18 * 1e18) / priceUsd1e18;

        return (TokenOut, priceUsd1e18);
    }
    /**
     * @notice Returns info about the current phase cap and progress.
     * @return phaseIndex Current phase index (0,1,2).
     * @return hardCapUsd1e18 Phase hardcap in 1e18 USD.
     * @return raisedUsd1e18 Phase raised amount in 1e18 USD.
     * @return remainingUsd1e18 Remaining raise room in 1e18 USD.
     * @return active Whether current phase is active.
     */
    function quotePhaseRemaining()
        external
        view
        returns (
            uint8 phaseIndex,
            uint256 hardCapUsd1e18,
            uint256 raisedUsd1e18,
            uint256 remainingUsd1e18,
            bool active
        )
    {
        phaseIndex = currentPhase;
        Phase memory p = phases[phaseIndex];

        hardCapUsd1e18 = p.hardCapUsd1e18;
        raisedUsd1e18 = p.raisedUsd1e18;
        active = p.active;

        if (p.raisedUsd1e18 >= p.hardCapUsd1e18) {
            remainingUsd1e18 = 0;
        } else {
            remainingUsd1e18 = p.hardCapUsd1e18 - p.raisedUsd1e18;
        }

        return (
            phaseIndex,
            hardCapUsd1e18,
            raisedUsd1e18,
            remainingUsd1e18,
            active
        );
    }
    /**
     * @notice Returns lock end info for current phase.
     * @return saleEndTs Sale end timestamp.
     * @return lockDurationSec Lock duration for current phase (seconds).
     * @return unlockTs Global unlock timestamp for current phase locks.
     */
    function quoteLockEndTimestamp()
        external
        view
        returns (uint256 saleEndTs, uint64 lockDurationSec, uint256 unlockTs)
    {
        saleEndTs = saleEnd;
        lockDurationSec = phaseLockDurations[currentPhase];
        unlockTs = saleEndTs + lockDurationSec;
        return (saleEndTs, lockDurationSec, unlockTs);
    }
    /**
     * @notice Returns high-level presale stats for frontend dashboard.
     * @return phaseIndex Current phase index.
     * @return saleStartTs Sale start timestamp.
     * @return saleEndTs Sale end timestamp.
     * @return active Whether sale is globally active (time + phase).
     * @return totalRaisedUsd1e18 Sum of raisedUsd across all phases.
     */
    function quotePresaleStats()
        external
        view
        returns (
            uint8 phaseIndex,
            uint256 saleStartTs,
            uint256 saleEndTs,
            bool active,
            uint256 totalRaisedUsd1e18
        )
    {
        phaseIndex = currentPhase;
        saleStartTs = saleStart;
        saleEndTs = saleEnd;

        // time-based active + phase active
        bool timeOk = block.timestamp >= saleStartTs &&
            block.timestamp <= saleEndTs;
        active = timeOk && phases[phaseIndex].active;

        uint256 totalRaised;
        for (uint8 i = 0; i < 3; i++) {
            totalRaised += phases[i].raisedUsd1e18;
        }
        totalRaisedUsd1e18 = totalRaised;

        return (phaseIndex, saleStartTs, saleEndTs, active, totalRaisedUsd1e18);
    }
}