import Foundation
import AppKit
import CoreGraphics
import CoreText

let base = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let root = base.appendingPathComponent("Belege", isDirectory: true)
try FileManager.default.createDirectory(at: root.appendingPathComponent("2025"), withIntermediateDirectories: true)
try FileManager.default.createDirectory(at: root.appendingPathComponent("Verträge"), withIntermediateDirectories: true)

func text(_ value: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, _ context: CGContext, color: CGColor = CGColor(gray: 0.15, alpha: 1)) {
    let font = CTFontCreateWithName("Helvetica" as CFString, size, nil)
    context.textPosition = CGPoint(x: x, y: y)
    CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: value, attributes: [.font: font, .foregroundColor: color])), context)
}
func pdf(_ url: URL, title: String, raster: Bool = false) throws {
    var bounds = CGRect(x: 0, y: 0, width: 595, height: 842)
    let consumer = CGDataConsumer(url: url as CFURL)!
    let output = CGContext(consumer: consumer, mediaBox: &bounds, nil)!
    output.beginPDFPage(nil)
    let context: CGContext
    if raster {
        context = CGContext(data: nil, width: 1190, height: 1684, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.scaleBy(x: 2, y: 2)
    } else { context = output }
    context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(bounds)
    let teal = CGColor(red: 0.08, green: 0.40, blue: 0.45, alpha: 1)
    text("NORDLICHT STUDIO", 48, 768, 13, context, color: teal)
    text("Design & Produktion", 48, 748, 9, context)
    text(title, 48, 644, 31, context)
    text("Beispieldokument für den Anwendungstest", 48, 616, 10, context)
    text("An: Musterkunde · Hamburg", 48, 563, 11, context)
    text("Datum: 25. November 2026", 48, 541, 11, context)
    context.setFillColor(teal); context.fill(CGRect(x: 48, y: 480, width: 499, height: 2))
    text("LEISTUNG", 48, 458, 9, context, color: teal)
    text("BETRAG", 460, 458, 9, context, color: teal)
    text("Konzept und Gestaltung", 48, 417, 12, context)
    text("840,00 EUR", 460, 417, 12, context)
    text("Produktion und Abstimmung", 48, 381, 12, context)
    text("360,00 EUR", 460, 381, 12, context)
    context.setStrokeColor(CGColor(gray: 0.82, alpha: 1)); context.setLineWidth(0.5)
    context.move(to: CGPoint(x: 48, y: 350)); context.addLine(to: CGPoint(x: 547, y: 350)); context.strokePath()
    text("Gesamtbetrag", 48, 322, 14, context, color: teal)
    text("1.200,00 EUR", 443, 322, 14, context, color: teal)
    text("Vielen Dank für die Zusammenarbeit.", 48, 230, 11, context)
    text("Testdatei · Keine echten Kundendaten", 48, 64, 8, context)
    if raster { output.draw(context.makeImage()!, in: bounds) }
    output.endPDFPage(); output.closePDF()
}
try pdf(root.appendingPathComponent("01 Rechnung – Studio.pdf"), title: "Rechnung 2026-042")
try pdf(root.appendingPathComponent("02 Projektübersicht.pdf"), title: "Projektübersicht")
try pdf(root.appendingPathComponent("03 Eingescannter Beleg.pdf"), title: "Rechnung als Scan", raster: true)
try pdf(root.appendingPathComponent("2025/Rechnung Dezember.pdf"), title: "Rechnung Dezember")
try pdf(base.appendingPathComponent("Import.pdf"), title: "Importierte Rechnung")
print(root.path)
