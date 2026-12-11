import Testing

/// Each test's kind, by which a test plan or a run picks tests (CONTRIBUTING.md, Test plans).
extension Tag {
    /// Holds the engine to Spektrafilm's own output, read from `golden/`, so without the reference
    /// data it can't run (`portReport` reads what `tools/port_report.py` hands it instead).
    @Tag static var parity: Self
    /// Checks what the code works out from what it's given, with no reference data.
    @Tag static var logic: Self
}
