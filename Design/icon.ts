// Draws the TouchOTP app icon as SVG. Original artwork: Apple's SF Symbols may not be used in app icons.
// Usage: bun Design/icon.ts <output folder>
const out = process.argv[2] ?? ".";
const f = (n: number) => n.toFixed(2);

// Shield outline centered on x=0, from y=-h to y=h.
function shield(w: number, h: number): string {
  return `M0 ${f(-h)} C${f(w*.30)} ${f(-h*.80)} ${f(w*.68)} ${f(-h*.70)} ${f(w*.90)} ${f(-h*.68)} Q${f(w)} ${f(-h*.67)} ${f(w)} ${f(-h*.55)}
   L${f(w)} ${f(-h*.02)} C${f(w)} ${f(h*.48)} ${f(w*.55)} ${f(h*.80)} 0 ${f(h)}
   C${f(-w*.55)} ${f(h*.80)} ${f(-w)} ${f(h*.48)} ${f(-w)} ${f(-h*.02)} L${f(-w)} ${f(-h*.55)} Q${f(-w)} ${f(-h*.67)} ${f(-w*.90)} ${f(-h*.68)}
   C${f(-w*.68)} ${f(-h*.70)} ${f(-w*.30)} ${f(-h*.80)} 0 ${f(-h)}Z`;
}

// Fingerprint: nested ridges around a core, trimmed by an oval, with a few breaks.
// Each ridge is sampled as points so it can be cut cleanly with round ends.
function print(size: number, stroke: number, color: string, count = 5): string {
  const A = 100, B = 122, step = 19.5*4/(count-1), cy = -8;
  const inside = (x: number, y: number) => (x/A)**2 + ((y+2)/B)**2 <= 1;
  const paths: string[] = [];
  // break ranges per ridge in "t": -1 = end of left leg, 0 = top, 1 = end of right leg
  const breaks: [number,number][][] = count < 5 ? [[],[],[],[],[]] : [[], [[.50,.62]], [[-.47,-.37]], [[.20,.29],[-.80,-.70]], [[-.30,-.22],[.62,.71]]];
  for (let k = 0; k < count; k++) {
    const r = 9 + step*k;
    const pts: [number,number,number][] = [];
    for (let i = -400; i <= 400; i++) {
      const s = i/400, a = Math.abs(s), side = Math.sign(s);
      let x: number, y: number;
      if (a <= .45) { const t = s/.45*Math.PI/2; x = r*Math.sin(t); y = cy - r*1.06*Math.cos(t); }
      else { const d = (a-.45)/.55; y = cy + d*128; x = side*r - d*d*(side < 0 ? 16 : 20); }
      if (k === 0 && side > 0 && a > .62) continue;      // the core ends in a short hook
      if (inside(x,y) && !breaks[k].some(([p,q]) => s >= p && s <= q)) pts.push([x,y,i]); 
    }
    let run: [number,number,number][] = [];
    const flush = () => { if (run.length > 14) paths.push("M"+run.filter((_,i) => i%5===0 || i===run.length-1).map(p => `${f(p[0])} ${f(p[1])}`).join("L")); run = []; };
    for (const p of pts) { if (run.length && p[2] !== run[run.length-1][2]+1) flush(); run.push(p); }
    flush();
  }
  return `<g transform="scale(${f(size/B)})" fill="none" stroke="${color}" stroke-width="${stroke}" stroke-linecap="round" stroke-linejoin="round">${paths.map(d => `<path d="${d}"/>`).join("")}</g>`;
}
const tile = (fill: string, defs: string, body: string) => `<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024"><defs>${defs}</defs><rect x="100" y="100" width="824" height="824" rx="186" fill="${fill}"/>${body}</svg>`;
const grad = (id: string, a: string, b: string) => `<linearGradient id="${id}" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="${a}"/><stop offset="1" stop-color="${b}"/></linearGradient>`;

// A: white shield on teal, the print inside it.
const A = tile("url(#bg)", grad("bg","#2FB5A2","#0C6B60") + grad("sh","#FFFFFF","#DDF1ED"),
  `<g transform="translate(512 516)"><path d="${shield(262,316)}" fill="url(#sh)"/><g transform="translate(0 -14)">${print(206,11.5,"#0B6158")}</g></g>`);
// B: teal outlined shield on near-black, a larger light print laid over its edge.
const s = shield(248,300);
const B = tile("url(#bg)", grad("bg","#26323A","#0E1519") + grad("sh","#35C4AF","#148272") +
  `<mask id="cut"><rect x="-512" y="-512" width="1024" height="1024" fill="white"/><ellipse cx="104" cy="112" rx="206" ry="242" fill="black"/></mask>`,
  `<g transform="translate(470 478)"><g mask="url(#cut)"><path d="${s}" fill="url(#sh)"/></g><g transform="translate(104 112)">${print(212,11.5,"#F2FFFC")}</g></g>`);
await Bun.write(`${out}/icon-a.svg`,A); await Bun.write(`${out}/icon-b.svg`,B);
