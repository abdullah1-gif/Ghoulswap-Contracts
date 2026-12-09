
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.28;

interface IHRC719Association {
    function associate() external returns (int64 responseCode);

    function isAssociated() external view returns (bool);
}
