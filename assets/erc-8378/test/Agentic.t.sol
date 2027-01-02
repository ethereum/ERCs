// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import "forge-std/Test.sol";

import "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import "@openzeppelin/contracts/utils/introspection/IERC165.sol";

import "../contracts/agentic/Router.sol";
import "../contracts/agentic/Core.sol";
import "../contracts/agentic/Permissions.sol";
import "../contracts/agentic/Agentic.sol";
import "../contracts/agentic/AgenticEngine.sol";
import "../contracts/interfaces/IAgenticToken.sol";
import "../contracts/interfaces/spec/IERC8378.sol";
import "../contracts/interfaces/spec/IERC8378NonZeroSum.sol";
import "../contracts/interfaces/spec/IERC8378Permissions.sol";
import "../contracts/mock/AssetToken.sol";
import "../contracts/libraries/Lib.sol";

contract AgenticTokenTest is Test {
    Router public router;
    Core public core;
    Permissions public permissions;
    Agentic public tokenLogic;
    AgenticEngine public engine;
    AssetToken public usdt;

    address public admin = address(0x1);
    address public feeCollector = address(0x2);
    address public customer1 = address(0x3);
    address public customer2 = address(0x4);
    address public nonprofitMinter = address(0x5);

    uint64 public constant UPPER_SPEED_LIMIT = 10;
    uint64 public constant UPPER_QUALITY_LIMIT = 1000;
    uint64 public constant COMMERCIAL = 0;
    uint64 public constant NONPROFIT = 1;

    function setUp() public {
        vm.warp(1_700_000_000);

        usdt = new AssetToken("USDT", "USDT", 1_000_000);

        core = new Core();
        permissions = new Permissions();
        tokenLogic = new Agentic();

        router = new Router(
            address(core),
            address(permissions),
            address(tokenLogic),
            "AgenticToken",
            "AGNT"
        );

        engine = new AgenticEngine(
            address(router),
            address(usdt),
            feeCollector
        );

        _token().setEngine(address(engine));
        engine.setUpperParamLimits(UPPER_SPEED_LIMIT, UPPER_QUALITY_LIMIT);
        engine.updateWhitelist(nonprofitMinter, true);

        router.transferOwnership(admin);
        engine.transferOwnership(admin);

        _fundUsdt(customer1, 100_000e18);
        _fundUsdt(customer2, 100_000e18);
        _fundUsdt(nonprofitMinter, 100_000e18);
    }

    // ====== HELPERS ======

    function _token() internal view returns (IAgenticToken) {
        return IAgenticToken(address(router));
    }

    function _fundUsdt(address account, uint256 amount) internal {
        vm.startPrank(account);
        usdt.mint(amount);
        usdt.approve(address(engine), type(uint256).max);
        vm.stopPrank();
    }

    function _mint(
        address caller,
        address to,
        uint256 amount,
        uint64 sectorVal,
        uint64 speedVal,
        uint64 qualityVal
    ) internal {
        vm.prank(caller);
        engine.mint(to, amount, sectorVal, speedVal, qualityVal);
    }

    function _expectedUsdt(
        uint256 amount,
        uint64 speedVal,
        uint64 qualityVal
    ) internal pure returns (uint256) {
        return
            (uint256(1e6) *
                (uint256(speedVal) + 1) *
                (uint256(qualityVal) + 1) *
                amount) / 1e8;
    }

    // ====== DEPLOYMENT & CONFIG ======

    function test_Deployment_State() public view {
        assertEq(_token().name(), "AgenticToken");
        assertEq(_token().symbol(), "AGNT");
        assertEq(_token().decimals(), 18);
        assertEq(_token().totalSupply(), 0);
        assertEq(_token().NUMBER_OF_PARAMETERS(), 3);
        assertEq(_token().engine(), address(engine));
        assertEq(_token().upperSpeedLimit(), UPPER_SPEED_LIMIT);
        assertEq(_token().upperQualityLimit(), UPPER_QUALITY_LIMIT);

        IERC8378.ParamConfig[] memory cfg = _token().paramConfig();
        assertEq(cfg.length, 3);
        assertEq(cfg[0].name, "sector");
        assertEq(cfg[0].decimals, 0);
        assertFalse(cfg[0].isMutable);
        assertEq(cfg[1].name, "speed");
        assertEq(cfg[1].decimals, 0);
        assertTrue(cfg[1].isMutable);
        assertEq(cfg[2].name, "quality");
        assertEq(cfg[2].decimals, 0);
        assertTrue(cfg[2].isMutable);

        assertTrue(_token().supportsInterface(type(IERC8378).interfaceId));
        assertTrue(
            _token().supportsInterface(type(IERC8378Permissions).interfaceId)
        );
        assertTrue(_token().supportsInterface(type(IERC165).interfaceId));
        assertTrue(_token().supportsInterface(type(IERC20).interfaceId));
        assertTrue(
            _token().supportsInterface(type(IERC20Metadata).interfaceId)
        );
        assertTrue(_token().supportsInterface(type(IAgenticToken).interfaceId));
        assertFalse(
            _token().supportsInterface(type(IERC8378NonZeroSum).interfaceId)
        );
        assertFalse(_token().supportsInterface(bytes4(0xffffffff)));
    }

    function test_SetUpperParamLimits_OnlyEngine() public {
        vm.prank(admin);
        vm.expectRevert("Not engine");
        _token().setUpperParamLimits(20, 2000);

        vm.prank(admin);
        vm.expectRevert("Invalid limit");
        engine.setUpperParamLimits(0, 1000);

        vm.prank(admin);
        vm.expectRevert("Invalid limit");
        engine.setUpperParamLimits(10, 0);

        vm.prank(admin);
        engine.setUpperParamLimits(15, 2000);
        assertEq(_token().upperSpeedLimit(), 15);
        assertEq(_token().upperQualityLimit(), 2000);
    }

    // ====== MINTING & PARAMETER INITIALIZATION ======

    function test_Mint_Commercial_Success() public {
        uint256 amount = 100e18;
        uint256 cost = _expectedUsdt(amount, 4, 7);
        uint256 usdtBefore = usdt.balanceOf(customer1);

        _mint(customer1, customer1, amount, COMMERCIAL, 4, 7);

        assertEq(_token().balanceOf(customer1), amount);
        assertEq(_token().totalSupply(), amount);
        assertEq(_token().sector(customer1, 0), COMMERCIAL);
        assertEq(_token().speed(customer1, 0), 4);
        assertEq(_token().quality(customer1, 0), 7);
        assertEq(usdt.balanceOf(customer1), usdtBefore - cost);

        uint64[] memory params = _token().allParametersOf(customer1, 0);
        assertEq(params.length, 3);
        assertEq(params[0], COMMERCIAL);
        assertEq(params[1], 4);
        assertEq(params[2], 7);
    }

    function test_Mint_ZeroSpeedAndQuality_Success() public {
        uint256 amount = 100e18;
        _mint(customer1, customer1, amount, COMMERCIAL, 0, 0);

        assertEq(_token().balanceOf(customer1), amount);
        assertEq(_token().sector(customer1, 0), COMMERCIAL);
        assertEq(_token().speed(customer1, 0), 0);
        assertEq(_token().quality(customer1, 0), 0);
    }

    function test_Mint_Nonprofit_WhitelistCheck() public {
        vm.prank(customer1);
        vm.expectRevert("Not whitelisted");
        engine.mint(customer1, 100e18, NONPROFIT, 3, 5);

        _mint(nonprofitMinter, customer1, 100e18, NONPROFIT, 3, 5);
        assertEq(_token().balanceOf(customer1), 100e18);
        assertEq(_token().sector(customer1, 0), NONPROFIT);
    }

    function test_Mint_Reverts() public {
        vm.prank(customer1);
        vm.expectRevert("Not engine");
        _token().mint(customer1, 100e18, COMMERCIAL, 1, 1);

        vm.prank(address(engine));
        vm.expectRevert("Void amount");
        _token().mint(customer1, 0, COMMERCIAL, 1, 1);

        vm.prank(customer1);
        vm.expectRevert("Invalid sector");
        engine.mint(customer1, 100e18, 2, 1, 1);

        vm.prank(customer1);
        vm.expectRevert("Speed out of range");
        engine.mint(customer1, 100e18, COMMERCIAL, UPPER_SPEED_LIMIT + 1, 1);

        vm.prank(customer1);
        vm.expectRevert("Quality out of range");
        engine.mint(customer1, 100e18, COMMERCIAL, 1, UPPER_QUALITY_LIMIT + 1);
    }

    function test_Mint_ExistingBalance_MutatesSpeedAndQuality() public {
        uint256 a1 = 100e18;
        uint256 a2 = 200e18;
        uint64 s1 = 2;
        uint64 q1 = 500;
        uint64 s2 = 8;
        uint64 q2 = 900;

        _mint(customer1, customer1, a1, COMMERCIAL, s1, q1);
        _mint(customer1, customer1, a2, COMMERCIAL, s2, q2);

        uint64 expectedSpeed = Lib.clampedWeightedAverage(
            s2,
            a2,
            s1,
            a1,
            UPPER_SPEED_LIMIT
        );
        uint64 expectedQuality = Lib.mutateQuality(
            s2,
            q2,
            a2,
            s1,
            q1,
            a1,
            expectedSpeed,
            UPPER_QUALITY_LIMIT
        );

        assertEq(_token().speed(customer1, 0), expectedSpeed);
        assertEq(_token().quality(customer1, 0), expectedQuality);
        assertEq(_token().balanceOf(customer1), a1 + a2);

        // Conserved product invariant: post-merge value <= sum of pre-merge values
        uint256 preValue =
            (uint256(s1) + 1) * (uint256(q1) + 1) * a1 +
                (uint256(s2) + 1) * (uint256(q2) + 1) * a2;
        uint256 postValue =
            (uint256(expectedSpeed) + 1) *
                (uint256(expectedQuality) + 1) *
                (a1 + a2);
        assertLe(postValue, preValue);
    }

    function test_Mint_Revert_SectorConflict() public {
        _mint(customer1, customer1, 100e18, COMMERCIAL, 2, 3);

        vm.prank(nonprofitMinter);
        vm.expectRevert("Immutable sector conflict");
        engine.mint(customer1, 100e18, NONPROFIT, 2, 3);
    }

    // ====== REDEMPTION & PARAMETER RESET ======

    function test_Redeem_PartialAndFull_CommercialFee() public {
        uint256 amount = 100e18;
        _mint(customer1, customer1, amount, COMMERCIAL, 3, 5);

        uint256 usdtBefore = usdt.balanceOf(customer1);
        uint256 feeBefore = usdt.balanceOf(feeCollector);

        uint256 half = 50e18;
        uint256 grossHalf = _expectedUsdt(half, 3, 5);
        uint256 feeHalf = (grossHalf * 3e6) / 1e8;

        vm.prank(customer1);
        engine.redeem(0, half);

        assertEq(_token().balanceOf(customer1), half);
        assertEq(_token().sector(customer1, 0), COMMERCIAL);
        assertEq(_token().speed(customer1, 0), 3);
        assertEq(_token().quality(customer1, 0), 5);
        assertEq(usdt.balanceOf(customer1), usdtBefore + grossHalf - feeHalf);
        assertEq(usdt.balanceOf(feeCollector), feeBefore + feeHalf);

        vm.prank(customer1);
        engine.redeem(0, half);

        assertEq(_token().balanceOf(customer1), 0);
        assertEq(_token().totalSupply(), 0);
        assertEq(_token().sector(customer1, 0), 0);
        assertEq(_token().speed(customer1, 0), 0);
        assertEq(_token().quality(customer1, 0), 0);
    }

    function test_Redeem_Nonprofit_NonWhitelistedHolderGetsLowerFee() public {
        uint256 amount = 100e18;
        _mint(nonprofitMinter, customer1, amount, NONPROFIT, 4, 6);

        // Transfer nonprofit tokens to another non-whitelisted holder
        vm.prank(customer1);
        _token().transfer(customer2, amount);

        uint256 usdtBefore = usdt.balanceOf(customer2);
        uint256 feeBefore = usdt.balanceOf(feeCollector);

        uint256 gross = _expectedUsdt(amount, 4, 6);
        uint256 expectedFee = (gross * 1e6) / 1e8;

        vm.prank(customer2);
        engine.redeem(0, amount);

        assertEq(usdt.balanceOf(customer2), usdtBefore + gross - expectedFee);
        assertEq(usdt.balanceOf(feeCollector), feeBefore + expectedFee);
    }

    function test_Burn_Reverts() public {
        _mint(customer1, customer1, 100e18, COMMERCIAL, 2, 2);

        vm.prank(customer1);
        vm.expectRevert("Not engine");
        _token().burn(customer1, 0, 10e18);

        vm.prank(address(engine));
        vm.expectRevert("Void amount");
        _token().burn(customer1, 0, 0);

        vm.prank(address(engine));
        vm.expectRevert("Insufficient balance");
        _token().burn(customer1, 0, 101e18);

        vm.prank(address(engine));
        vm.expectRevert("Not super account");
        _token().burn(customer1, 1, 10e18);
    }

    // ====== TRANSFERS & SUB-ACCOUNTS ======

    function test_Transfer_NormalToEmpty_CopiesAndResetsSender() public {
        _mint(customer1, customer1, 100e18, COMMERCIAL, 4, 8);

        vm.prank(customer1);
        _token().transfer(customer2, 100e18);

        assertEq(_token().balanceOf(customer1), 0);
        assertEq(_token().sector(customer1, 0), 0);
        assertEq(_token().speed(customer1, 0), 0);
        assertEq(_token().quality(customer1, 0), 0);

        assertEq(_token().balanceOf(customer2), 100e18);
        assertEq(_token().sector(customer2, 0), COMMERCIAL);
        assertEq(_token().speed(customer2, 0), 4);
        assertEq(_token().quality(customer2, 0), 8);
    }

    function test_Transfer_SameSector_MutatesSpeedAndQuality() public {
        _mint(customer1, customer1, 100e18, COMMERCIAL, 10, 1000);
        _mint(customer2, customer2, 100e18, COMMERCIAL, 0, 0);

        vm.prank(customer1);
        _token().transfer(customer2, 100e18);

        uint64 expectedSpeed = Lib.clampedWeightedAverage(
            10,
            100e18,
            0,
            100e18,
            UPPER_SPEED_LIMIT
        );
        uint64 expectedQuality = Lib.mutateQuality(
            10,
            1000,
            100e18,
            0,
            0,
            100e18,
            expectedSpeed,
            UPPER_QUALITY_LIMIT
        );

        assertEq(_token().speed(customer2, 0), expectedSpeed);
        assertEq(_token().quality(customer2, 0), expectedQuality);
        assertEq(_token().balanceOf(customer2), 200e18);
    }

    function test_Transfer_Revert_SectorConflict() public {
        _mint(customer1, customer1, 100e18, COMMERCIAL, 3, 3);
        _mint(nonprofitMinter, customer2, 100e18, NONPROFIT, 3, 3);

        vm.prank(customer1);
        vm.expectRevert("Immutable sector conflict");
        _token().transfer(customer2, 50e18);
    }

    function test_Transfer_Self_ChecksBalanceAndPreservesState() public {
        vm.prank(customer1);
        vm.expectRevert("Insufficient balance");
        _token().transfer(customer1, 1e18);

        _mint(customer1, customer1, 100e18, COMMERCIAL, 4, 6);
        vm.prank(customer1);
        _token().transfer(customer1, 50e18);

        assertEq(_token().balanceOf(customer1), 100e18);
        assertEq(_token().speed(customer1, 0), 4);
        assertEq(_token().quality(customer1, 0), 6);
    }

    function test_SubAccounts_IsolateCommercialAndNonprofitSectors() public {
        _mint(customer1, customer1, 100e18, COMMERCIAL, 5, 5);

        vm.startPrank(customer1);
        _token().convertToSuper();
        uint48 sub1 = _token().createSubAccount();
        assertEq(sub1, 1);
        _token().parametricTransfer(0, customer1, 1, 100e18);
        vm.stopPrank();

        // Sub 0 is now empty; can receive nonprofit tokens while sub 1 holds commercial
        _mint(nonprofitMinter, customer1, 50e18, NONPROFIT, 7, 9);

        assertEq(_token().parametricBalanceOf(customer1, 0), 50e18);
        assertEq(_token().sector(customer1, 0), NONPROFIT);
        assertEq(_token().parametricBalanceOf(customer1, 1), 100e18);
        assertEq(_token().sector(customer1, 1), COMMERCIAL);
        assertEq(_token().balanceOf(customer1), 150e18);

        // Moving sub 1 (commercial) into sub 0 (nonprofit) must revert
        vm.prank(customer1);
        vm.expectRevert("Immutable sector conflict");
        _token().parametricTransfer(1, customer1, 0, 10e18);
    }

    // ====== ZERO-VALUE TRANSFERS ======

    function test_ZeroTransfer_PreservesStateAndChecksRules() public {
        _mint(customer1, customer1, 100e18, COMMERCIAL, 4, 6);
        _mint(customer2, customer2, 100e18, COMMERCIAL, 8, 2);

        vm.startPrank(customer1);
        _token().convertToSuper();
        _token().createSubAccount();
        _token().parametricTransfer(0, customer1, 1, 50e18);
        _token().approveForSub(1, customer2, 40e18, true, 0);
        vm.stopPrank();

        // Zero-value transferFrom with oneOff allowance must NOT consume oneOff
        vm.prank(customer2);
        _token().parametricTransferFrom(customer1, 1, customer2, 0, 0);

        (uint256 subAmt, bool oneOff, ) = _token().allowanceOf(
            customer1,
            1,
            customer2
        );
        assertEq(subAmt, 40e18);
        assertTrue(oneOff);
        assertEq(_token().speed(customer2, 0), 8);
        assertEq(_token().quality(customer2, 0), 2);

        // Zero-value transfer must still revert on permission violation
        vm.prank(customer2);
        _token().permitForSub(0, 1, true, 7, 10, false);

        vm.prank(customer1);
        vm.expectRevert("Permission violation");
        _token().transfer(customer2, 0);

        // Disable permission and test immutable sector conflict on zero-value transfer
        vm.prank(customer2);
        _token().permitForSub(0, 1, false, 0, 0, false);

        _mint(nonprofitMinter, nonprofitMinter, 100e18, NONPROFIT, 8, 2);
        vm.prank(nonprofitMinter);
        vm.expectRevert("Immutable sector conflict");
        _token().transfer(customer2, 0);
    }

    // ====== ALLOWANCES ======

    function test_Allowances_SubOneOffCommittedUntilAndInfinite() public {
        _mint(customer1, customer1, 500e18, COMMERCIAL, 4, 4);

        vm.startPrank(customer1);
        _token().convertToSuper();
        _token().createSubAccount();
        _token().createSubAccount();
        _token().parametricTransfer(0, customer1, 1, 200e18);
        _token().parametricTransfer(0, customer1, 2, 200e18);

        // Cannot commit with zero amount
        uint64 future = uint64(block.timestamp + 1000);
        vm.expectRevert("Commitment requires positive sub allowance");
        _token().approveForSub(1, customer2, 0, false, future);

        _token().approve(customer2, 300e18);
        _token().approveForSub(1, customer2, 100e18, true, future);

        // Standard approve() cannot reduce total below committed sub
        vm.expectRevert("Committed allowance can't be reduced");
        _token().approve(customer2, 50e18);
        vm.stopPrank();

        // Spend from sub 2 uses general allowance (300 - 100 = 200)
        vm.prank(customer2);
        _token().parametricTransferFrom(customer1, 2, customer2, 0, 50e18);
        assertEq(_token().allowance(customer1, customer2), 250e18);

        // Spend from sub 1 consumes entire oneOff sub-allowance and clears commitment
        vm.prank(customer2);
        _token().parametricTransferFrom(customer1, 1, customer2, 0, 20e18);
        (uint256 subAmt, bool oneOff, uint64 committed) = _token().allowanceOf(
            customer1,
            1,
            customer2
        );
        assertEq(subAmt, 0);
        assertFalse(oneOff);
        assertEq(committed, 0);
        assertEq(_token().allowance(customer1, customer2), 150e18);

        // Infinite general approval on Super account
        vm.prank(customer1);
        _token().approve(customer2, type(uint256).max);
        assertEq(_token().nonZeroSpenderCount(customer1), 1);
        vm.prank(customer2);
        _token().parametricTransferFrom(customer1, 2, customer2, 0, 50e18);
        assertEq(_token().allowance(customer1, customer2), type(uint256).max);
        assertEq(_token().nonZeroSpenderCount(customer1), 1);

        // Revoking clears nonZeroSpenderCount; approveForSub alone increments/decrements count
        vm.startPrank(customer1);
        _token().approve(customer2, 0);
        assertEq(_token().nonZeroSpenderCount(customer1), 0);

        _token().approveForSub(1, customer2, 40e18, false, 0);
        assertEq(_token().nonZeroSpenderCount(customer1), 1);
        _token().approveForSub(1, customer2, 0, false, 0);
        assertEq(_token().nonZeroSpenderCount(customer1), 0);
        vm.stopPrank();
    }

    // ====== PERMISSIONS ======

    function test_Permissions_ImmutableRevertAndMutableEnforcement() public {
        _mint(customer1, customer1, 100e18, COMMERCIAL, 3, 8);
        _mint(customer2, customer2, 100e18, COMMERCIAL, 6, 5);

        // Immutable parameter (index 0 = sector) cannot have permissions
        vm.startPrank(customer2);
        vm.expectRevert("Cannot set permission on immutable param");
        _token().permitForSub(0, 0, true, 0, 1, false);

        vm.expectRevert("Immutable param has no permission");
        _token().permissionOf(customer2, 0, 0);

        // Set permissions on speed (index 1) and quality (index 2)
        _token().permitForSub(0, 2, true, 6, 10, false);
        _token().permitForSub(0, 1, true, 5, 10, true);
        vm.stopPrank();

        // allPermissionsOf returns sorted ascending by paramIndex
        IERC8378Permissions.IndexedPermission[] memory allPerms = _token()
            .allPermissionsOf(customer2, 0);
        assertEq(allPerms.length, 2);
        assertEq(allPerms[0].paramIndex, 1);
        assertEq(allPerms[1].paramIndex, 2);

        // customer1 has speed=3 (<5), so inbound transfer to customer2 reverts
        vm.prank(customer1);
        vm.expectRevert("Permission violation");
        _token().transfer(customer2, 20e18);

        // Soft flag on speed exempts owner (customer2) transferring between own sub-accounts
        vm.startPrank(customer2);
        _token().convertToSuper();
        _token().createSubAccount();
        _token().parametricTransfer(0, customer2, 1, 50e18);
        vm.stopPrank();

        // Mint speed=2 (below min 5) to customer3, transfer to customer2's sub 1 (no permission on sub 1)
        _mint(customer1, customer1, 50e18, COMMERCIAL, 2, 7);
        vm.prank(customer1);
        _token().parametricTransfer(0, customer2, 1, 50e18);

        // Owner transfers from sub 1 (speed < 5) to sub 0 (soft permission speed >= 5): exempt!
        vm.prank(customer2);
        _token().parametricTransfer(1, customer2, 0, 20e18);
        assertEq(_token().parametricBalanceOf(customer2, 0), 70e18);
    }
}
