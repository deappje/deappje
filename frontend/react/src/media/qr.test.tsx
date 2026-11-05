// @vitest-environment jsdom
import { cleanup, render, screen } from "@testing-library/react";
import { afterEach, describe, expect, it } from "vitest";
import { Qr, qrPath } from "./Qr";
import { scanQr } from "./testing";

afterEach(cleanup);

describe("the QR code", () => {
  it("draws each run of dark modules as one rectangle", () => {
    expect(qrPath([[true, true, false, true], [false, false, false, false], [false, true, true, true]])).toBe("M0 0h2v1h-2zM3 0h1v1h-1zM1 2h3v1h-3z");
    expect(qrPath([[false]])).toBe("");
  });

  it("is read back as the text it was given: a link with its fragment, a fingerprint", () => {
    for (const text of ["https://app.example/join/ABCD2345#k7mq-x2vd-9hpt-w4nb", "k7mq-x2vd-9hpt", "x".repeat(300)]) {
      render(<Qr text={text} label="A code" />);
      const svg = screen.getByRole("img", { name: "A code" });
      expect(scanQr(svg)).toBe(text);
      // Dark on white with a quiet zone of four modules, whatever the page's colours.
      expect(svg.querySelector("rect")!.getAttribute("fill")).toBe("#fff");
      expect(svg.querySelector("path")!.getAttribute("fill")).toBe("#000");
      expect(svg.querySelector("path")!.getAttribute("d")).toMatch(/^M4 4h7v1h-7z/);
      cleanup();
    }
  });
});
