import encodeQR from "qr";
import { useMemo } from "react";

/** The dark modules of a QR code as one SVG path: each run of dark modules in a row is one rectangle. */
export function qrPath(modules: boolean[][]): string {
  let d = "";
  modules.forEach((row, y) => {
    for (let x = 0; x < row.length; x++) {
      if (!row[x]) continue;
      let run = 1;
      while (row[x + run]) run += 1;
      d += `M${x} ${y}h${run}v1h-${run}z`;
      x += run;
    }
  });
  return d;
}

/**
 * A QR code of a text, drawn here: nothing is fetched and the text leaves
 * the page only through a camera. Always dark on white with its quiet
 * zone, whatever the page's colours, since that is what a scanner reads.
 */
export function Qr({ text, label }: { text: string; label: string }) {
  const modules = useMemo(() => encodeQR(text, "raw", { ecc: "medium", border: 4 }), [text]);
  const size = modules.length;
  return (
    <svg className="qr" viewBox={`0 0 ${size} ${size}`} role="img" aria-label={label} shapeRendering="crispEdges">
      <rect width={size} height={size} fill="#fff" />
      <path d={qrPath(modules)} fill="#000" />
    </svg>
  );
}
