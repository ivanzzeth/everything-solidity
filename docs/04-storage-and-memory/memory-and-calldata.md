---
authors: [ivanzzeth]
created: 2022-03-25
status: stable
description: "memory 与 calldata 的布局和使用规则"
---

# 内存与 Calldata 的布局

## 内存的布局

Solidity保留四个32字节的槽，特定的字节范围(包括端点)被使用如下：

- `0x00` - `0x3f` (64 bytes): 为 hash 函数留出暂存空间（scratch space）
- `0x40` - `0x5f` (32 bytes): 当前分配的内存大小(又称，空闲内存指针，free memory pointer)
- `0x60` - `0x7f` (32 bytes): 零槽（zero slot）

暂存空间能在语句间使用（例如，在内联汇编中）。零槽用作动态内存数组的初始值，并且不应该被写入（空闲内存指针最初指向 `0x80`）。

Solidity 总是将新对象放在空闲内存指针处，内存永远不会被释放(这在将来可能会改变)。

Solidity 中，内存数组的元素总是占用 32 字节的倍数（对于 `bytes1[]` 是这样，但对 `bytes` 和 `string` 不是）。多维内存数组是指向内存数组的指针。动态数组的长度存储在数组的第一个槽中，后面跟着数组元素。

> WARNING
>
> 在Solidity中有一些操作需要大于64字节的临时内存区域，因此无法装入暂存空间。它们将被放置在空闲内存所指向的位置，但是由于它们的生存期很短，指针不会被更新。内存可能被置零，也可能不被置零。因此，我们不应该期望空闲内存指向被置零的内存。
>
> 虽然使用 `msize` 来到达一个绝对为零的内存区域似乎是一个好主意，但是使用这样一个非临时的指针而不更新空闲内存指针可能会产生意想不到的结果。

### 与存储布局的差异

如上所述，内存中的布局不同于存储中的布局。下面是一些例子：

#### 在数组上的差异示例

下面的数组在存储中占用 32 字节（1个存储槽），而在内存中占用 128 字节（4个元素，每个都占 32 字节）。

```solidity
uint8[4] a;
```

#### 在结构体布局的差异示例

下面的结构体在存储中占用 96 字节（3个 32字节槽），但在内存中占用 128 字节（4个字段，每个占 32 字节）。

```solidity
struct S {
    uint a;
    uint b;
    uint8 c;
    uint8 d;
}
```


## Calldata 的布局

假定函数调用的输入数据采用[ABI 规范](https://docs.soliditylang.org/en/v0.8.11/abi-spec.html#abi)定义的格式。其中，ABI 规范要求将参数填充为 32 字节的倍数。内部函数调用使用不同的约定。

合约构造函数的参数直接附加在合约代码的末尾，同样采用 ABI 编码。构造函数将通过硬编码的偏移量访问它们，而不是使用 `codesize` 操作码，因为在将数据附加到代码时这当然会改变。


## 清除变量

当一个值小于 256 位，这个情况下剩余比特必须清空。在任何可能由于剩余比特的脏数据受到不利影响的操作之前，Solidity 编译器会去清理这些剩余比特。例如，在写一个值到内存之前，剩余比特需要清空，因为内存的内容可以用于计算哈希值或作为一个消息调用的数据发送。相似地，在存储一个值到存储之前，剩余比特需要清空，否则会干扰数据。

注意，通过内联汇编访问不被认为是这样的操作：如果你使用内联汇编访问小于 256 位的solididity变量，编译器不能保证该值被正确清理。

此外，如果紧随其后的操作不受影响，我们不会清除比特。例如，由于 `JUMPI` 指令认为任何非零值都为 `true`，所以在将布尔值用作 `JUMPI` 的条件之前，我们不会清除它们。

除了上面的设计原则外，Solidity 编译器在将输入数据加载到堆栈时也会清理输入数据。 不同的类型有不同的清理无效值的规则：

| Type              | Valid Values       | Invalid Values Mean                                          |
| ----------------- | ------------------ | ------------------------------------------------------------ |
| enum of n members | 0 until n - 1      | exception                                                    |
| bool              | 0 or 1             | 1                                                            |
| signed integers   | sign-extended word | currently silently wraps; in the future exceptions will be thrown |
| unsigned integers | higher bits zeroed | currently silently wraps; in the future exceptions will be thrown |
