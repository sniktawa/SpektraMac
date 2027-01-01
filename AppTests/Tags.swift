import Testing

/// Each test's kind, by which a test plan or a run picks tests (CONTRIBUTING.md, Test plans).
extension Tag {
    /// Checks what the code works out from what it's given.
    @Tag static var logic: Self
    /// Compares how a view looks with the picture the maintainer approved.
    @Tag static var picture: Self
}
