// SPDX-License-Identifier: CC0-1.0
pragma solidity ^0.8.24;
import "./JuryArbiter.t.sol";
contract Bomb { fallback() external { assembly { return(0, 98000) } } }
contract BombTest is JuryArbiterTest {
  function test_draw_must_fit_one_million() public {
    vm.etch(worker, address(new Bomb()).code);
    _open(); jury.startDraw(id);
    address(rnd).call{gas: 1_000_000}(abi.encodeCall(rnd.deliver, (1, 1)));
    (uint8 p,,,,,,) = jury.roundOf(id, 1);
    assertEq(p, 2, "panel seated");
  }
  function test_control_plain_worker_seats_at_one_million() public {
    _open(); jury.startDraw(id);
    address(rnd).call{gas: 1_000_000}(abi.encodeCall(rnd.deliver, (1, 1)));
    (uint8 p,,,,,,) = jury.roundOf(id, 1);
    assertEq(p, 2, "panel seated");
  }
}
