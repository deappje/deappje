import { createContext, useContext } from "react";
import { canvasRaster, type Raster } from "./image";

/** How this platform decodes and draws a picked image: the canvas, unless a test says otherwise. */
export const RasterContext = createContext<Raster>(canvasRaster);

export function useRaster(): Raster {
  return useContext(RasterContext);
}
