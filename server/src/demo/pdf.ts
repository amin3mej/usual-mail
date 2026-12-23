// The demo's attachments: a page that says which file it is, so an app's preview has something to show.

/** A one-page PDF of exactly `size` bytes (more when that is too few for a PDF) with `title` on its page. */
export function samplePdf(title: string, size: number): Uint8Array {
  const line = (text: string) => `(${text.replace(/[^\x20-\x7e]/g, "?").replace(/[\\()]/g, "\\$&")}) Tj`;
  const page = `BT /F1 22 Tf 72 740 Td ${line(title)} 0 -30 Td /F1 12 Tf ${line("A made-up file of Usual Mail's demo.")} ET`;
  const smallest = write(page, 0);
  return new TextEncoder().encode(write(page, Math.max(0, size - smallest.length)));
}

function write(page: string, padding: number): string {
  const objects = [
    "<< /Type /Catalog /Pages 2 0 R >>",
    "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
    "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>",
    stream(page),
    "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
    // Nothing on the page uses it: it brings the file to the size the sample gives.
    stream(" ".repeat(padding)),
  ];
  let text = "%PDF-1.4\n";
  const starts = objects.map((object, index) => {
    const start = text.length;
    text += `${index + 1} 0 obj\n${object}\nendobj\n`;
    return start;
  });
  const table = text.length;
  text += `xref\n0 ${objects.length + 1}\n0000000000 65535 f \n${starts.map((at) => `${ten(at)} 00000 n \n`).join("")}`;
  return `${text}trailer\n<< /Size ${objects.length + 1} /Root 1 0 R >>\nstartxref\n${ten(table)}\n%%EOF\n`;
}

const stream = (content: string) => `<< /Length ${ten(content.length)} >>\nstream\n${content}\nendstream`;

/** Ten digits, whatever the number, so padding moves nothing else. */
const ten = (n: number) => String(n).padStart(10, "0");
