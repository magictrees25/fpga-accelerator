.syntax unified
.cpu cortex-a9
.arm
.section .text.start,"ax"
.global _start
_start:
    cpsid if
    ldr sp, =0x0002fff0
    bl board_main
1:  b 1b
