/* コシミュレーション用リンカスクリプト（RAM は 0x8000_0000 から 32KB） */
OUTPUT_ARCH(riscv)
ENTRY(_start)

SECTIONS
{
    . = 0x80000000;
    .text : { *(.text*) }
    . = ALIGN(8);
    .tohost : { *(.tohost) }
    . = ALIGN(8);
    .data : { *(.data*) }
    .bss : { *(.bss*) }
    /DISCARD/ : { *(.comment) *(.riscv.attributes) *(.note*) }
}
