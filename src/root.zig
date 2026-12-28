const wire = struct {
    const reader = @import("wire/reader.zig");
    const writer = @import("wire/writer.zig");

    pub const Reader = reader.Reader;
    pub const ReadError = reader.ReadError;
    pub const Writer = writer.Writer;
    pub const WriterError = writer.WriteError;
};

test {
    _ = wire.Reader;
    _ = wire.Writer;
}
