// Writes the .DS_Store that tells Finder how to show the installer window: make-dmg-layout.swift /Volumes/Name
//
// Finder has no other way to set this without controlling it by script, which would need a permission.
// The format is undocumented: a small B-tree of (file name, property, value) inside a block allocator.
import Foundation

let volume = CommandLine.arguments[1]

extension Data {
    mutating func append(_ value: UInt32) { Swift.withUnsafeBytes(of: value.bigEndian) { append(contentsOf: $0) } }
    func padded(to size: Int) -> Data {
        precondition(count <= size, "The layout doesn't fit its block")
        return self + Data(count: size - count)
    }
}

/// The background is stored as an old-style alias, which only these old functions can make.
func alias(to path: String) -> Data {
    typealias MakeRef =
        @convention(c) (UnsafePointer<CChar>, UnsafeMutableRawPointer, UnsafeMutableRawPointer?) -> Int32
    typealias NewAlias =
        @convention(c) (
            UnsafeRawPointer?, UnsafeRawPointer, UnsafeMutablePointer<UnsafeMutablePointer<UnsafeMutableRawPointer>?>
        ) -> Int16
    typealias AliasSize = @convention(c) (UnsafeMutablePointer<UnsafeMutableRawPointer>) -> Int
    let services = dlopen("/System/Library/Frameworks/CoreServices.framework/CoreServices", RTLD_NOW)
    guard let makeRef = dlsym(services, "FSPathMakeRef"), let newAlias = dlsym(services, "FSNewAlias"),
        let aliasSize = dlsym(services, "GetAliasSize")
    else { fatalError("This macOS can no longer make aliases") }
    var file = [UInt8](repeating: 0, count: 80), folder = file
    var handle: UnsafeMutablePointer<UnsafeMutableRawPointer>?
    guard unsafeBitCast(makeRef, to: MakeRef.self)(path, &file, nil) == 0,
        unsafeBitCast(makeRef, to: MakeRef.self)(volume, &folder, nil) == 0,
        unsafeBitCast(newAlias, to: NewAlias.self)(folder, file, &handle) == 0, let handle
    else { fatalError("Couldn't make an alias to \(path)") }
    return Data(bytes: handle.pointee, count: unsafeBitCast(aliasSize, to: AliasSize.self)(handle))
}

func record(_ file: String, _ property: String, _ type: String, _ value: Data) -> Data {
    let name = Array(file.utf16)
    var data = Data()
    data.append(UInt32(name.count))
    for unit in name { data.append(contentsOf: [UInt8(unit >> 8), UInt8(unit & 0xff)]) }
    data.append(Data((property + type).utf8))
    if type == "blob" { data.append(UInt32(value.count)) }
    return data + value
}

func propertyList(_ values: [String: Any]) throws -> Data {
    try PropertyListSerialization.data(fromPropertyList: values, format: .binary, options: 0)
}

func position(x: UInt32, y: UInt32) -> Data {
    var data = Data()
    data.append(x)
    data.append(y)
    return data + Data([0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0, 0])
}

let window = try propertyList([
    // 28 points taller than the background, for the title bar.
    "WindowBounds": "{{240, 240}, {640, 428}}", "ShowSidebar": false, "ShowToolbar": false, "ShowStatusBar": false,
    "ShowTabView": false, "ShowPathbar": false, "ContainerShowSidebar": false,
])
let icons = try propertyList([
    "viewOptionsVersion": 1, "arrangeBy": "none", "iconSize": 112.0, "textSize": 13.0, "labelOnBottom": true,
    "gridSpacing": 100.0, "gridOffsetX": 0.0, "gridOffsetY": 0.0, "showIconPreview": true, "showItemInfo": false,
    "backgroundType": 2, "backgroundColorRed": 1.0, "backgroundColorGreen": 1.0, "backgroundColorBlue": 1.0,
    "backgroundImageAlias": alias(to: volume + "/.background/background.tiff"),
])
// In the order Finder expects: by file name, then property.
let records = [
    record(".", "bwsp", "blob", window),
    record(".", "icvp", "blob", icons),
    record(".", "vSrn", "long", Data([0, 0, 0, 1])),
    record(".", "vstl", "type", Data("icnv".utf8)),
    record("Applications", "Iloc", "blob", position(x: 470, y: 205)),
    record("Umbrafold.app", "Iloc", "blob", position(x: 170, y: 205)),
]

// Three blocks, each at an offset that is a multiple of its size.
let directory = (offset: 2048, log2Size: 11), header = (offset: 32, log2Size: 5), tree = (offset: 4096, log2Size: 12)

var treeBlock = Data()
treeBlock.append(UInt32(0))  // A single leaf.
treeBlock.append(UInt32(records.count))
for record in records { treeBlock.append(record) }

var headerBlock = Data()
for value in [2, 0, records.count, 1, 4096] { headerBlock.append(UInt32(value)) }  // The tree is block 2.

var directoryBlock = Data()
directoryBlock.append(UInt32(3))
directoryBlock.append(UInt32(0))
let addresses = [directory, header, tree].map { UInt32($0.offset | $0.log2Size) }
for index in 0..<256 { directoryBlock.append(index < addresses.count ? addresses[index] : 0) }
directoryBlock.append(UInt32(1))
directoryBlock.append(Data([4]) + Data("DSDB".utf8))
directoryBlock.append(UInt32(1))  // The header is block 1.
// Free space, by power of two: what lies between the blocks above, and everything after them.
for power in 0..<32 {
    let isFree = (6...10).contains(power) || (13...30).contains(power)
    directoryBlock.append(UInt32(isFree ? 1 : 0))
    if isFree { directoryBlock.append(UInt32(1) << power) }
}

var file = Data()
file.append(UInt32(1))
file.append(Data("Bud1".utf8))
for value in [directory.offset, 1 << directory.log2Size, directory.offset] { file.append(UInt32(value)) }
file = file.padded(to: 4 + header.offset) + headerBlock.padded(to: 32)
file = file.padded(to: 4 + directory.offset) + directoryBlock.padded(to: 2048) + treeBlock.padded(to: 4096)
try file.write(to: URL(fileURLWithPath: volume + "/.DS_Store"))
