import { describe, expect, it } from "vitest";
import { PDFDocument, StandardFonts } from "pdf-lib";
import { zipSync, unzipSync, strToU8 } from "fflate";
import { compressFile } from "./compress";
describe("attachment compression", () => {
  it("pdf and docx shrink and stay valid", async () => {
    const doc = await PDFDocument.create(); const font = await doc.embedFont(StandardFonts.Helvetica);
    for (let i = 0; i < 40; i++) { const p = doc.addPage(); for (let j = 0; j < 40; j++) p.drawText(`Line ${j} of page ${i}: Treelogy expense receipt`, { x: 20, y: 800 - j * 18, size: 10, font }); }
    const raw = await doc.save({ useObjectStreams: false });
    const pdf = await compressFile(new File([raw as BlobPart], "a.pdf", { type: "application/pdf" }));
    expect(pdf.file.size).toBeLessThan(raw.byteLength * 0.8);
    const back = await PDFDocument.load(new Uint8Array(await pdf.file.arrayBuffer()));
    expect(back.getPageCount()).toBe(40);
    const zip = zipSync({ "word/document.xml": strToU8("<w:p>hello</w:p>".repeat(20000)) }, { level: 1 });
    const docx = await compressFile(new File([zip as BlobPart], "a.docx", { type: "application/vnd.openxmlformats-officedocument.wordprocessingml.document" }));
    expect(Object.keys(unzipSync(new Uint8Array(await docx.file.arrayBuffer())))).toEqual(["word/document.xml"]);
    const csv = await compressFile(new File(["a,b\n"], "x.csv", { type: "text/csv" }));
    expect(csv.file.name).toBe("x.csv");
  });
});
