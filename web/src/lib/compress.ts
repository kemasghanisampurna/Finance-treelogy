/**
 * Shrinks an attachment in the browser before it is uploaded, without a loss
 * anyone can see. The server then stores what is left zstd-compressed when
 * that still saves something (see backend `routes::upload_file`).
 *
 * - Photos and scans (JPEG, PNG, WebP): re-encoded as WebP at high quality,
 *   never wider than an A4 page at 300 dpi (3508 px); EXIF rotation applied.
 * - PDFs: rewritten with object streams, and every large embedded JPEG
 *   (scanned pages, photos of receipts) re-encoded at the same 300 dpi cap.
 * - Word, Excel and ZIP files: re-deflated at the highest level.
 *
 * Whatever does not get at least 5% smaller is uploaded untouched, so a file
 * can only shrink. Everything runs off the main thread where the browser
 * allows it (OffscreenCanvas, createImageBitmap).
 */

export type Compressed = { file: File; originalName: string; originalBytes: number };

/** Longest side kept for images: an A4 page at 300 dpi. */
const MAX_SIDE = 3508;
/** WebP/JPEG quality: visually lossless for documents and photos. */
const QUALITY = 0.86;
/** A result is kept only when it saves at least this share. */
const MIN_SAVING = 0.05;

const OFFICE = /\.(docx|xlsx|pptx|zip)$/i;

const smaller = (candidate: Blob | Uint8Array, original: number) => {
  const n = candidate instanceof Blob ? candidate.size : candidate.byteLength;
  return n > 0 && n <= original * (1 - MIN_SAVING);
};
const rename = (name: string, ext: string) => name.replace(/\.[^.]+$/, "") + ext;

function fit(width: number, height: number, max = MAX_SIDE) {
  const scale = Math.min(1, max / Math.max(width, height));
  return { width: Math.max(1, Math.round(width * scale)), height: Math.max(1, Math.round(height * scale)) };
}

async function encode(bitmap: ImageBitmap, width: number, height: number, type: "image/webp" | "image/jpeg", opaque = false): Promise<Blob | null> {
  try {
    if (typeof OffscreenCanvas !== "undefined") {
      const canvas = new OffscreenCanvas(width, height);
      const ctx = canvas.getContext("2d", { alpha: !opaque });
      if (!ctx) return null;
      if (opaque) { ctx.fillStyle = "#fff"; ctx.fillRect(0, 0, width, height); }
      ctx.imageSmoothingQuality = "high";
      ctx.drawImage(bitmap, 0, 0, width, height);
      const blob = await canvas.convertToBlob({ type, quality: QUALITY });
      return blob.type === type ? blob : null;
    }
    const canvas = document.createElement("canvas");
    canvas.width = width; canvas.height = height;
    const ctx = canvas.getContext("2d", { alpha: !opaque });
    if (!ctx) return null;
    if (opaque) { ctx.fillStyle = "#fff"; ctx.fillRect(0, 0, width, height); }
    ctx.imageSmoothingQuality = "high";
    ctx.drawImage(bitmap, 0, 0, width, height);
    const blob = await new Promise<Blob | null>((resolve) => canvas.toBlob(resolve, type, QUALITY));
    return blob?.type === type ? blob : null;
  } catch {
    return null;
  }
}

async function compressImage(file: File): Promise<File | null> {
  const bitmap = await createImageBitmap(file, { imageOrientation: "from-image" }).catch(() => null);
  if (!bitmap) return null;
  try {
    const { width, height } = fit(bitmap.width, bitmap.height);
    const webp = await encode(bitmap, width, height, "image/webp");
    if (webp && smaller(webp, file.size)) return new File([webp], rename(file.name, ".webp"), { type: "image/webp", lastModified: file.lastModified });
    return null;
  } finally {
    bitmap.close();
  }
}

/** Re-encodes one embedded JPEG of a PDF; null when it would not get smaller. */
async function shrinkJpeg(bytes: Uint8Array): Promise<{ bytes: Uint8Array; width: number; height: number } | null> {
  const bitmap = await createImageBitmap(new Blob([bytes as BlobPart], { type: "image/jpeg" })).catch(() => null);
  if (!bitmap) return null;
  try {
    const { width, height } = fit(bitmap.width, bitmap.height);
    const blob = await encode(bitmap, width, height, "image/jpeg", true);
    if (!blob || !smaller(blob, bytes.byteLength)) return null;
    return { bytes: new Uint8Array(await blob.arrayBuffer()), width, height };
  } finally {
    bitmap.close();
  }
}

async function compressPdf(file: File): Promise<File | null> {
  const { PDFDocument, PDFName, PDFNumber, PDFRawStream, PDFArray } = await import("pdf-lib");
  const source = new Uint8Array(await file.arrayBuffer());
  const doc = await PDFDocument.load(source, { updateMetadata: false }).catch(() => null);
  if (!doc) return null; // encrypted or damaged: leave it alone

  const name = (value: unknown) => (value instanceof PDFName ? value.asString() : null);
  for (const [ref, object] of doc.context.enumerateIndirectObjects()) {
    if (!(object instanceof PDFRawStream)) continue;
    const dict = object.dict;
    if (name(dict.get(PDFName.of("Subtype"))) !== "/Image") continue;
    const filter = dict.get(PDFName.of("Filter"));
    const filterName = filter instanceof PDFArray ? (filter.size() === 1 ? name(filter.get(0)) : null) : name(filter);
    if (filterName !== "/DCTDecode" || object.contents.byteLength < 48 * 1024) continue;
    if (dict.get(PDFName.of("Decode")) || dict.get(PDFName.of("ImageMask"))) continue;
    // Only colour spaces a canvas reproduces: RGB, grey, or an RGB ICC profile.
    const cs = dict.get(PDFName.of("ColorSpace"));
    const csName = name(cs);
    let keepColorSpace = false;
    if (csName === "/DeviceRGB") keepColorSpace = true;
    else if (csName === "/DeviceGray") keepColorSpace = false;
    else if (cs instanceof PDFArray && name(cs.get(0)) === "/ICCBased") {
      const profile = doc.context.lookup(cs.get(1));
      const n = profile instanceof PDFRawStream ? profile.dict.get(PDFName.of("N")) : null;
      if (!(n instanceof PDFNumber) || n.asNumber() !== 3) continue;
      keepColorSpace = true;
    } else continue;

    const shrunk = await shrinkJpeg(object.contents);
    if (!shrunk) continue;
    dict.set(PDFName.of("Width"), PDFNumber.of(shrunk.width));
    dict.set(PDFName.of("Height"), PDFNumber.of(shrunk.height));
    dict.set(PDFName.of("BitsPerComponent"), PDFNumber.of(8));
    dict.set(PDFName.of("Filter"), PDFName.of("DCTDecode"));
    dict.delete(PDFName.of("DecodeParms"));
    if (!keepColorSpace) dict.set(PDFName.of("ColorSpace"), PDFName.of("DeviceRGB"));
    doc.context.assign(ref, PDFRawStream.of(dict, shrunk.bytes));
  }

  const out = await doc.save({ useObjectStreams: true, addDefaultPage: false, updateFieldAppearances: false }).catch(() => null);
  if (!out || !smaller(out, file.size)) return null;
  return new File([out as BlobPart], file.name, { type: "application/pdf", lastModified: file.lastModified });
}

async function compressZip(file: File): Promise<File | null> {
  const { unzipSync, zipSync } = await import("fflate");
  try {
    const entries = unzipSync(new Uint8Array(await file.arrayBuffer()));
    // Media inside Office files is already compressed; storing it again saves the work.
    const packed = zipSync(
      Object.fromEntries(Object.entries(entries).map(([path, data]) => [path, [data, { level: /\.(png|jpe?g|gif|webp|mp4|zip)$/i.test(path) ? 0 : 9 }]])),
      { level: 9 },
    );
    return smaller(packed, file.size) ? new File([packed as BlobPart], file.name, { type: file.type, lastModified: file.lastModified }) : null;
  } catch {
    return null; // encrypted or not really a ZIP
  }
}

/** Shrinks one file as far as it goes without visible loss; the original when nothing helps. */
export async function compressFile(file: File): Promise<Compressed> {
  const base = { originalName: file.name, originalBytes: file.size };
  let out: File | null = null;
  try {
    if (/^image\/(jpeg|png|webp)$/.test(file.type)) out = await compressImage(file);
    else if (file.type === "application/pdf" || /\.pdf$/i.test(file.name)) out = await compressPdf(file);
    else if (OFFICE.test(file.name)) out = await compressZip(file);
  } catch {
    out = null;
  }
  return { ...base, file: out ?? file };
}

export const formatBytes = (bytes: number) =>
  bytes >= 1024 * 1024 ? `${(bytes / 1024 / 1024).toFixed(1)} MB` : `${Math.max(1, Math.round(bytes / 1024))} KB`;
