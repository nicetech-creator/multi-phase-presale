// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/access/Ownable.sol";

/**
 * @title SimpleTokenLocker
 * @notice Minimal locker for TOKEN bought during presale.
 * One lock record per buyer per source (we just accumulate).
 */
contract TokenvestTokenLocker is Ownable {
    struct LockInfo {
        uint256 amount;
        uint64 unlockTime;
    }

    IERC20 public immutable token;
    mapping(address => LockInfo) public locks;

    event Locked(address indexed user, uint256 amount, uint64 unlockTime);
    event Claimed(address indexed user, uint256 amount);

    constructor(IERC20 _token) Ownable(msg.sender) {
        require(address(_token) != address(0), "Locker: zero token");
        token = _token;
    }

    /**
     * @notice Called by presale contract to create/update user lock.
     * @dev Presale must send tokens to THIS contract before calling.
     */
    function lockFor(
        address user,
        uint256 amount,
        uint64 unlockTime
    ) external onlyOwner {
        require(user != address(0), "Locker: zero user");
        require(amount > 0, "Locker: zero amount");
        LockInfo storage info = locks[user];

        // Extend unlock time if later than previous
        if (unlockTime > info.unlockTime) {
            info.unlockTime = unlockTime;
        }

        info.amount += amount;

        emit Locked(user, amount, unlockTime);
    }

    function claim() external {
        LockInfo storage info = locks[msg.sender];
        require(info.amount > 0, "Locker: nothing to claim");
        require(block.timestamp >= info.unlockTime, "Locker: still locked");

        uint256 amt = info.amount;
        info.amount = 0;

        require(token.transfer(msg.sender, amt), "Locker: transfer failed");
        emit Claimed(msg.sender, amt);
    }

    // In case of accidental dust or migration – callable by owner/DAO later.
    function sweep(address to, uint256 amount) external onlyOwner {
        require(to != address(0), "Locker: zero to");
        token.transfer(to, amount);
    }
}