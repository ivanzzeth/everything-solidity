---
authors: [ivanzzeth]
created: 2023-10-20
status: stable
description: "ecrecover 的原理与安全用法"
---

# Cryptography

## Ecrecover

### Convert signature bytes to (r, s, v)

下面的代码演示 `ecrecover` 的原理。生产环境不要直接用裸 `ecrecover`，它有两个坑：

- **不检查签名延展性**：对同一条消息，`(r, s)` 和 `(r, n - s)` 都是有效签名（`n` 是曲线的阶）。如果合约用签名本身去重，攻击者可以换一个 `s` 重放。正确做法是要求 `s` 落在下半区。
- **无效签名不会 revert**：它返回 `address(0)`，如果拿来和一个未初始化的地址比较，就会误判为验证通过。

请用 OpenZeppelin 的 `ECDSA.recover`，它会做这两项检查；如果签名方可能是合约钱包（Safe、EIP-7702 账户等），用 `SignatureChecker`，它额外支持 EIP-1271。

```solidity
// Input: 0x4fde044566e1288a60cebbc94458b2da86940d78ea2a92a993232726fb2ce78f797aef5eb003a2ca56ffec9e9cefe28f5666c352da36306c8ab807ac02d2f2441c
// Output:
// r: 0x4fde044566e1288a60cebbc94458b2da86940d78ea2a92a993232726fb2ce78f
// s: 0x797aef5eb003a2ca56ffec9e9cefe28f5666c352da36306c8ab807ac02d2f244
// v: 28
function convertSigBytes2RSV(bytes memory sig) public pure returns(bytes32 r, bytes32 s, uint8 v) {
    assembly {
        r := mload(add(sig, 32))
        s := mload(add(sig, 64))
        v := and(mload(add(sig, 65)), 255)
    }
    if (v < 27) v += 27;
}

// Output: 0x70997970C51812dc3A010C7d01b50e0d17dc79C8, true
function validation() public pure returns(address, bool) {
    bytes32 hash = 0xefcd4275fee6aa3a134bcb710d7906e5cb525d6b111877ff7fb620e00110ba48;
    bytes memory sig = hex"4fde044566e1288a60cebbc94458b2da86940d78ea2a92a993232726fb2ce78f797aef5eb003a2ca56ffec9e9cefe28f5666c352da36306c8ab807ac02d2f2441c";
    (bytes32 r, bytes32 s, uint8 v) = convertSigBytes2RSV(sig);
    address addr = ecrecover(hash, v, r, s);
    return (addr, addr == address(0x70997970C51812dc3A010C7d01b50e0d17dc79C8));
}
```


## How to sign data

### Personal Sign

```typescript
import {
    personalSign,
    recoverPersonalSignature,
    MsgParams,
    SignedMsgParams,
    TypedData
} from 'eth-sig-util'

const ethUtil = require('ethereumjs-util')

let privateKey = ethUtil.toBuffer('0x9a01f5c57e377e0239e6036b7b2d700454b760b2dab51390f1eeb2f64fe98b68')

let data = 'hello'
let msg: MsgParams<TypedData> = {
    data: data
}

let signature = personalSign(privateKey, msg)
console.log('signature: ', signature)

let signedMsg:SignedMsgParams<TypedData> = {
    data: msg.data,
    sig: signature
}

let address = recoverPersonalSignature(signedMsg)
console.log('address: ', address)
// Output: 
// signature:  0xa6fb700f874d5a293ce7ca1f7850cc2fcff5a5e79e65ee901428802c1bf9762e01395ce53844bd9b9dfb79d96bb9a558d257d21171f958a00d573d970a2387391c
// address:  0x11a449ed8eadacda0a290ad0ffee174fdf0b3f7a
```
