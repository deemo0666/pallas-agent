// PDFs the read tool opens on the phone (documents.cjs, patches/ios-read-pdf.diff). What the model reads when
// the text cannot be had (scanned pages, a password, a damaged file) is in App/Prompts/ToolErrors.swift under
// pdf_no_text, pdf_locked and pdf_unreadable. See index.cjs.
module.exports = {
  // Next to the engine's own read guidance, which says read is for text files.
  system: 'read also opens PDF files: it returns the text of their pages, one after another, with a line ' +
    'marking where each page starts. Use offset and limit to continue a long one, as with any file. A page that ' +
    'is a scan or a picture has no text to return.',
  // The line before each page's text when a PDF has more than one page.
  page: (number, count) => `[Page ${number} of ${count}]`,
  // The app did not answer in two minutes.
  timedOut: 'timeout: Opening the PDF took too long; nothing was read.',
  // The app's answer was not a list of pages.
  unreadable: 'pdf_unreadable: The PDF could not be read.',
};
