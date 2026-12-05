// Usage: node integration/reference.cjs <Octo emulator.js> <directory of locked ROMs> [--keypad]
const fs = require('node:fs');
const vm = require('node:vm');
const path = require('node:path');
const { createHash } = require('node:crypto');

const [emulator, roms] = process.argv.slice(2);
const sha256 = data => createHash('sha256').update(data).digest('hex');
const source = fs.readFileSync(emulator, 'utf8');
if (sha256(source) !== '5baa99790588bacba50947e7e0245eeb4123e4994e8c78e3926ba221fed0fb49') {
  throw Error('Expected Octo emulator at commit 9996bc9efc72bc2ef816f342a384a4d31efb15a2');
}
const host = vm.createContext({
  STATIC_KEYMAP: Object.fromEntries(Array.from({ length: 16 }, (_, key) => [key, { [key]: true }])),
  haltBreakpoint: message => { throw Error(message); }
});
vm.runInContext(source, host);

function readFrame(state) {
  const packed = Buffer.alloc(256);
  for (let pixel = 0; pixel < 2048; pixel++) {
    if (state.p[0][pixel]) packed[pixel >> 3] |= 128 >> (pixel & 7);
  }
  return packed;
}

const programs = [
  { name: 'pong1', id: 1, limit: 4096, period: 48, inputs: [[0, [1]], [16, [4]], [32, []]] },
  { name: 'pong2', id: 2, limit: 4096, period: 48, inputs: [[0, [1, 13]], [16, [4, 12]], [32, []]] },
  { name: 'invaders', id: 3, limit: 12288, hp: true, period: 90, inputs: [[0, [5, 6]], [25, [5, 4]], [45, []]] },
  { name: 'tetris', id: 4, limit: 6144, hp: true, period: 60, inputs: [[0, [4]], [8, [5]], [14, [6]], [24, [7]], [44, []]] },
  { name: 'corax', id: 5, limit: 5000, stopOnLoop: true, period: 1, inputs: [[0, []]] },
  { name: 'flags', id: 6, limit: 5000, stopOnLoop: true, period: 1, inputs: [[0, []]] },
];

function keypadFrames() {
  const screens = {};
  const rom = [...fs.readFileSync(path.join(roms, 'keypad.ch8'))];
  for (const [name, mode] of [['down', 1], ['up', 2]]) {
    const emu = new host.Emulator();
    emu.enableXO = false;
    emu.clipQuirks = true;
    emu.init({ rom });

    function advance(ticks, keys) {
      emu.keys = Object.fromEntries(keys.map(key => [key, true]));
      for (let tick = 0; tick < ticks * 3; tick++) {
        emu.dt = Math.max(0, emu.dt - 1);
        emu.st = Math.max(0, emu.st - 1);
        for (let step = 0; step < 16; step++) {
          emu.tick();
          if (emu.halted || emu.hires || emu.waiting) throw Error(name + ' unexpected keypad mode');
        }
      }
    }

    advance(12, []);
    advance(3, [mode]);
    const observations = {};
    for (const [label, keys] of [['released', []], ['bothHeld', [6, 15]], ['onlyFHeld', [15]]]) {
      advance(20, keys);
      const frame = sha256(readFrame(emu));
      advance(6, keys);
      if (sha256(readFrame(emu)) !== frame) throw Error(name + ' framebuffer is still changing at ' + label);
      observations[label] = frame;
    }
    advance(20, []);
    if (sha256(readFrame(emu)) !== observations.released) throw Error(name + ' frame did not recover');
    screens[name] = observations;
  }
  return screens;
}

function tracePrograms() {
  const oracle = {};
  for (const program of programs) {
    const { name, id, limit, period, inputs, stopOnLoop } = program;
    const emu = new host.Emulator();
    emu.enableXO = false;
    emu.clipQuirks = true;
    emu.shiftQuirks = emu.loadStoreQuirks = emu.jumpQuirks = Boolean(program.hp);
    vm.runInContext('globalThis.byteSeed = 1; Math.random = () => ((byteSeed = (byteSeed * 109 + 89) % 256) / 256)', host);
    emu.init({ rom: [...fs.readFileSync(path.join(roms, name + '.ch8'))] });
    const checks = [];
    for (let step = 1; step <= limit; step++) {
      if ((step - 1) % 16 === 0) {
        const tick = ((step - 1) / 16) % period;
        const [, keys] = inputs.findLast(([at]) => at <= tick);
        emu.keys = Object.fromEntries(keys.map(key => [key, true]));
        emu.dt = Math.max(0, emu.dt - 1);
        emu.st = Math.max(0, emu.st - 1);
      }
      const pc = emu.pc;
      emu.tick();
      if (emu.hires || emu.halted || emu.waiting) throw Error(name + ' unexpected mode at ' + pc.toString(16));
      const done = stopOnLoop && pc === emu.pc && emu.m[pc] >> 4 === 1;
      if (step <= 2 || step % 512 === 0 || step === limit || done) {
        checks.push({
          step, pc: emu.pc, idx: emu.i, dt: emu.dt, st: emu.st,
          reg: Buffer.from(emu.v).toString('hex'), stack: emu.r.slice(),
          frame: sha256(readFrame(emu)), ram: sha256(emu.m.subarray(512))
        });
      }
      if (done) break;
    }
    oracle[name] = { id, period, inputs, checks };
  }
  return oracle;
}

const fixture = process.argv[4] === '--keypad' ? keypadFrames() : tracePrograms();
console.log(JSON.stringify(fixture, null, 2));
