module

public import Oria
public import Oria.Datapack
meta import Oria
meta import Oria.Datapack

namespace Chip8.VM

open Oria Oria.Std

public def blankFrame : Array Int32 := Array.replicate 256 0
public def allDirty : Array Int32 := Array.replicate 32 1
public def blankRegisters : Array Int32 := Array.replicate 16 0

/-- Guest state and per-tick bookkeeping. RAM contains 4,096 words holding raw bytes;
the 64 × 32 framebuffer stores eight pixels per word, most significant bit first. -/
public structure Image where
  ram : Array Int32 := Array.replicate 4096 0
  reg : Array Int32 := blankRegisters
  frame : Array Int32 := blankFrame
  stack : Array Int32 := #[]
  pc : Int32 := 512
  idx : Int32 := 0
  dt : Int32 := 0
  st : Int32 := 0
  keys : Array Int32 := blankRegisters
  previousKeys : Array Int32 := blankRegisters
  waiting : Int32 := -1
  waitKey : Int32 := -1
  shiftX : Int32 := 0
  bulk : Int32 := 1
  jumpX : Int32 := 0
  logicReset : Int32 := 0
  vblank : Int32 := 0
  seed : Int32 := 1
  /-- 0 for normal execution, 1 for a fetch outside RAM, 2 for an invalid opcode,
  3 for an operand outside RAM, 4 for stack underflow, and 5 for stack overflow. -/
  fault : Int32 := 0
  dirty : Array Int32 := allDirty
  dirtyCount : Int32 := 32
  sound : Int32 := 0
  drawRowsLeft : Int32 := 0
  drawReady : Int32 := 0
  scales : Array Int32 := #[1, 2, 4, 8, 16, 32, 64, 128, 256]
  nibbles : Array Int32 := (Array.range 256).map fun i => Int32.ofNat ((i / 16) ^^^ (i % 16))
  deriving Nbt.Repr

public def cpu : Nbt.Global Image := Nbt.Global.init "state" (.key "cpu") {}

@[expose] public def memory : Grade :=
  ⟨Req.none, Eff.memoryRead ||| Eff.memoryWrite ||| Eff.failure⟩

public def register : Datapack.Builder Unit := Datapack.global cpu

-- Equal writes are successful guest operations even when native NBT reports no change.
private def write (field : Nbt.Access (Val Int32) Image Int32) (value : Val Int32) :=
  (Nbt.set cpu field (.i32 value)).ignore

private def putReg (x value : Val Int32) := write (Image.Nbt.reg.at x) value
private def putPC (value : Val Int32) := write Image.Nbt.pc value
private def putIdx (value : Val Int32) := write Image.Nbt.idx value

/-- Sticky guest faults retain the PC of the offending opcode. -/
private def fault (code : Val Int32) := write Image.Nbt.fault code

/-- Forget input on pause or dismount, including a pending release. An interrupted
Fx0A still waits for a fresh tap when play resumes. -/
@[mcfunction]
public def clearKeys := show Prog _ Unit from do
  (Nbt.set cpu Image.Nbt.keys (.literal blankRegisters)).ignore
  (Nbt.set cpu Image.Nbt.previousKeys (.literal blankRegisters)).ignore
  write Image.Nbt.waitKey (-1)

private def clearFrame := show Prog _ Unit from do
  (Nbt.set cpu Image.Nbt.frame (.literal blankFrame)).ignore
  (Nbt.set cpu Image.Nbt.dirty (.literal allDirty)).ignore
  write Image.Nbt.dirtyCount 32

/-- Reset after the cartridge loader copies its complete RAM image. The bulk setting
selects no I advance (0), I + X + 1 (1), or I + X (2). -/
@[mcfunction]
public def reset (shiftX bulk jumpX logicReset vblank : Val Int32) := show Prog _ Unit from do
  (Nbt.set cpu Image.Nbt.reg (.literal blankRegisters)).ignore
  (Nbt.set cpu Image.Nbt.stack (.literal #[])).ignore
  clearFrame
  clearKeys.call
  putPC 512
  putIdx 0
  write Image.Nbt.dt 0
  write Image.Nbt.st 0
  write Image.Nbt.waiting (-1)
  write Image.Nbt.shiftX shiftX
  write Image.Nbt.bulk bulk
  write Image.Nbt.jumpX jumpX
  write Image.Nbt.logicReset logicReset
  write Image.Nbt.vblank vblank
  write Image.Nbt.seed 1
  write Image.Nbt.fault 0
  write Image.Nbt.sound 0
  write Image.Nbt.drawRowsLeft 0
  write Image.Nbt.drawReady 0

/-- Call after replacing the held-key array. Fx0A consumes a rising edge and waits
until that particular key is released, including when another key is still held. -/
@[mcfunction]
public def sampleKeys : Prog memory Unit := do
  let destination ← cpu.waiting
  if destination >= 0 then
    let key ← cpu.waitKey
    if key >= 0 then
      let held ← cpu.keys[key]
      if held == 0 then
        let pc ← cpu.pc
        putReg destination key
        putPC (pc + 2)
        write Image.Nbt.waiting (-1)
        write Image.Nbt.waitKey (-1)
    else
      let rec press (k : Val Int32) : Prog memory Unit := do
        if k >= 16 then return Val.unit
        let held ← cpu.keys[k]
        if held == 1 then
          let prior ← cpu.previousKeys[k]
          if prior == 0 then
            write Image.Nbt.waitKey k
            return Val.unit
        press (k + 1)
      press 0
  (Nbt.copy cpu Image.Nbt.previousKeys cpu Image.Nbt.keys).ignore

@[mcfunction]
public def clock60 : Prog memory Unit := do
  let dt ← cpu.dt
  let st ← cpu.st
  if dt > 0 then write Image.Nbt.dt (dt - 1)
  if st > 0 then write Image.Nbt.st (st - 1)

private def xorByte (a b : Val Int32) := show Prog _ Int32 from do
  let ah ← a / 16
  let bh ← b / 16
  let al ← a % 16
  let bl ← b % 16
  let high ← cpu.nibbles[ah * 16 + bh]
  let low ← cpu.nibbles[al * 16 + bl]
  return high * 16 + low

private def drawByte (cell bits : Val Int32) : Prog memory Unit := do
  let old ← cpu.frame[cell]
  let next ← xorByte old bits
  write (Image.Nbt.frame.at cell) next
  -- The XOR equals the sum exactly when the bytes share no set bits.
  if old + bits != next then putReg 15 1

private def markDirty (row : Val Int32) : Prog memory Unit := do
  let marked ← cpu.dirty[row]
  if marked == 0 then
    write (Image.Nbt.dirty.at row) 1
    let count ← cpu.dirtyCount
    write Image.Nbt.dirtyCount (count + 1)

/-- Split each sprite row between at most two framebuffer bytes. The starting
coordinates wrap into the framebuffer and excess rows and columns are clipped. -/
@[mcfunction]
private def draw (rawX rawY rows base : Val Int32) : Prog memory Unit := do
  let x ← rawX % 64
  let y ← rawY % 32
  let column ← x / 8
  let offset ← x % 8
  let divisor ← cpu.scales[offset]
  let multiplier ← cpu.scales[8 - offset]
  putReg 15 0
  let rec drawRows (line : Val Int32) : Prog memory Unit := do
    let row := y + line
    if line >= rows || row >= 32 then return Val.unit
    let sprite ← cpu.ram[base + line]
    if sprite != 0 then
      let left ← sprite / divisor
      let right ← (sprite * multiplier) % 256
      let cell := row * 8 + column
      if left != 0 then drawByte cell left
      if right != 0 && column < 7 then drawByte (cell + 1) right
      if left != 0 || (right != 0 && column < 7) then markDirty row
    drawRows (line + 1)
  drawRows 0

private def withFlag (x value carry : Val Int32) := show Prog _ Unit from do
  let wrapped ← value % 256
  putReg x wrapped
  putReg 15 carry

private def finishLogic (x value : Val Int32) : Prog memory Unit := do
  putReg x value
  let reset ← cpu.logicReset
  if reset == 1 then putReg 15 0

@[mcfunction]
private def alu (x y op : Val Int32) : Prog memory Unit := do
  let a ← cpu.reg[x]
  let b ← cpu.reg[y]
  match op with
  | 0 => putReg x b
  | 1 =>
    let mixed ← xorByte a b
    let result ← (a + b + mixed) / 2
    finishLogic x result
  | 2 =>
    let mixed ← xorByte a b
    let result ← (a + b - mixed) / 2
    finishLogic x result
  | 3 =>
    let mixed ← xorByte a b
    finishLogic x mixed
  | 4 =>
    let value := a + b
    let carry ← value / 256
    withFlag x value carry
  | 5 =>
    if a >= b then withFlag x (a - b) 1 else withFlag x (a - b) 0
  | 7 =>
    if b >= a then withFlag x (b - a) 1 else withFlag x (b - a) 0
  | _ =>
    let shiftX ← cpu.shiftX
    let arg ← (show Prog .pure Int32 from do if shiftX == 1 then return a else return b)
    if op == 6 then
      let carry ← arg % 2
      let value ← arg / 2
      withFlag x value carry
    else
      let carry ← arg / 128
      withFlag x (arg * 2) carry

private def bcd (x : Val Int32) : Prog memory Int32 := do
  let i ← cpu.idx
  if i < 0 || i > 4093 then
    fault 3
    return 0
  let a ← cpu.reg[x]
  let hundreds ← a / 100
  let tensTotal ← a / 10
  let tens ← tensTotal % 10
  let units ← a % 10
  write (Image.Nbt.ram.at i) hundreds
  write (Image.Nbt.ram.at (i + 1)) tens
  write (Image.Nbt.ram.at (i + 2)) units
  return 1

@[mcfunction]
private def transfer (x lo : Val Int32) : Prog memory Int32 := do
  let i ← cpu.idx
  if i < 0 || i + x > 4095 then
    fault 3
    return 0
  let rec registers (j : Val Int32) : Prog memory Unit := do
    if j > x then return Val.unit
    if lo == 85 then
      let b ← cpu.reg[j]
      write (Image.Nbt.ram.at (i + j)) b
    else
      let b ← cpu.ram[i + j]
      putReg j b
    registers (j + 1)
  registers 0
  let mode ← cpu.bulk
  if mode == 1 then putIdx (i + x + 1)
  if mode == 2 then putIdx (i + x)
  return 1

@[mcfunction]
private def misc (x lo : Val Int32) : Prog memory Int32 := do
  match lo with
  | 7 =>
    let t ← cpu.dt
    putReg x t
  | 10 =>
    write Image.Nbt.waiting x
    write Image.Nbt.waitKey (-1)
    return 0
  | 21 =>
    let a ← cpu.reg[x]
    write Image.Nbt.dt a
  | 24 =>
    let a ← cpu.reg[x]
    write Image.Nbt.st a
    if a > 0 then write Image.Nbt.sound 1
  | 30 =>
    let a ← cpu.reg[x]
    let i ← cpu.idx
    let next ← (i + a) % 65536
    putIdx next
  | 41 =>
    let a ← cpu.reg[x]
    let digit ← a % 16
    putIdx (digit * 5)
  | 51 => return ← bcd x
  | 85 => return ← transfer.call x lo
  | 101 => return ← transfer.call x lo
  | _ =>
    fault 2
    return 0
  return 1

private def skip (pc : Val Int32) (yes : Val Bool) := show Prog _ Unit from do
  if yes then putPC (pc + 4) else putPC (pc + 2)

private def skipRegister (pc x lo kind : Val Int32) : Prog memory Unit := do
  let n ← lo % 16
  if n != 0 then
    fault 2
    return Val.unit
  let y ← lo / 16
  let a ← cpu.reg[x]
  let b ← cpu.reg[y]
  if kind == 5 then skip pc (a == b) else skip pc (a != b)

private def system (pc hi lo : Val Int32) : Prog memory Unit := do
  if hi == 0 && lo == 224 then
    clearFrame
    putPC (pc + 2)
  else if hi == 0 && lo == 238 then
    let depth ← Nbt.length cpu Image.Nbt.stack
    if depth == 0 then
      fault 4
      return Val.unit
    let target ← cpu.stack[-1]
    Nbt.remove cpu Image.Nbt.stack (-1)
    putPC target
  else
    fault 2

private def skipKey (pc x lo : Val Int32) : Prog memory Unit := do
  if lo != 158 && lo != 161 then
    fault 2
    return Val.unit
  let key ← cpu.reg[x]
  let held ← (show Prog _ Int32 from do
    if key >= 16 then return 0
    return ← cpu.keys[key])
  if lo == 158 then skip pc (held == 1)
  else skip pc (held == 0)

private def startDraw (pc x lo scheduled : Val Int32) : Prog memory Int32 := do
  let rows ← lo % 16
  if rows == 0 then
    fault 2
    return 0
  let base ← cpu.idx
  if base < 0 || base + rows > 4096 then
    fault 3
    return 0
  if scheduled == 1 then
    let ready ← cpu.drawReady
    if ready == 0 then return 0
    let left ← cpu.drawRowsLeft
    if rows > left then return 0
    write Image.Nbt.drawRowsLeft (left - rows)
    let vblank ← cpu.vblank
    if vblank == 1 then write Image.Nbt.drawReady 0
  let y ← lo / 16
  let vx ← cpu.reg[x]
  let vy ← cpu.reg[y]
  draw.call vx vy rows base
  putPC (pc + 2)
  return 1

@[mcfunction]
private def dispatch (scheduled : Val Int32) : Prog memory Int32 := do
  let err ← cpu.fault
  if err != 0 then return 0
  let awaiting ← cpu.waiting
  if awaiting >= 0 then return 0
  let pc ← cpu.pc
  if pc < 0 || pc > 4094 then
    fault 1
    return 0
  let hi ← cpu.ram[pc]
  let lo ← cpu.ram[pc + 1]
  let kind ← hi / 16
  let x ← hi % 16
  let address := x * 256 + lo
  match kind with
  | 0 => system pc hi lo
  | 1 => putPC address
  | 2 =>
    let depth ← Nbt.length cpu Image.Nbt.stack
    if depth >= 16 then
      fault 5
      return 0
    Nbt.append cpu Image.Nbt.stack (.i32 (pc + 2))
    putPC address
  | 3 =>
    let a ← cpu.reg[x]
    skip pc (a == lo)
  | 4 =>
    let a ← cpu.reg[x]
    skip pc (a != lo)
  | 5 => skipRegister pc x lo kind
  | 6 =>
    putReg x lo
    putPC (pc + 2)
  | 7 =>
    let old ← cpu.reg[x]
    let next ← (old + lo) % 256
    putReg x next
    putPC (pc + 2)
  | 8 =>
    let op ← lo % 16
    if op > 7 && op != 14 then
      fault 2
      return 0
    let y ← lo / 16
    alu.call x y op
    putPC (pc + 2)
  | 9 => skipRegister pc x lo kind
  | 10 =>
    putIdx address
    putPC (pc + 2)
  | 11 =>
    let mode ← cpu.jumpX
    let index ← (show Prog .pure Int32 from do if mode == 1 then return x else return 0)
    let offset ← cpu.reg[index]
    putPC (address + offset)
  | 12 =>
    let seed ← cpu.seed
    let next ← (seed * 109 + 89) % 256
    let mixed ← xorByte next lo
    let result ← (next + lo - mixed) / 2
    putReg x result
    write Image.Nbt.seed next
    putPC (pc + 2)
  | 13 => return ← startDraw pc x lo scheduled
  | 14 => skipKey pc x lo
  | 15 =>
    let advance ← misc.call x lo
    if advance == 0 then return 0
    putPC (pc + 2)
  | _ =>
    fault 2
    return 0
  return 1

/-- Execute one instruction, without charging timer or vblank slots. -/
@[mcfunction]
public def step := show Prog _ Unit from do
  (dispatch.call 0).ignore

@[mcfunction]
private def runSlice (count : Val Int32) : Prog memory Unit := do
  clock60.call
  if count <= 0 then return Val.unit
  write Image.Nbt.drawReady 1
  let rec loop (remaining : Val Int32) : Prog memory Unit := do
    if remaining <= 0 then return Val.unit
    let advanced ← dispatch.call 1
    if advanced == 0 then return Val.unit
    loop (remaining - 1)
  loop count

/-- One 20 Hz host tick contains three 60 Hz timer slices. Cap guest instructions
and charge sprite rows against a separate budget before entering a draw. A deferred
draw stays at its PC, so it can finish intact on the next eligible slice. -/
@[mcfunction]
public def runTick (speed : Val Int32) : Prog memory Unit := do
  write Image.Nbt.drawRowsLeft 48
  let st ← cpu.st
  if st > 0 then write Image.Nbt.sound 1 else write Image.Nbt.sound 0
  let budget ← (show Prog .pure Int32 from do
    if speed > 48 then return 48
    if speed < 0 then return 0
    return speed)
  let first ← budget / 3
  let second ← (budget + 1) / 3
  let third ← (budget + 2) / 3
  runSlice.call first
  runSlice.call second
  runSlice.call third

end Chip8.VM
