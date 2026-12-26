# Developing HttpCooldown

The shipping project lives in `src/KeelMatrix.HttpCooldown`, its tests in `tests`,
and the packaged example in `examples/SharedPool`.

- Read the affected public XML documentation and tests before changing behavior.
- Run `dotnet test KeelMatrix.HttpCooldown.slnx -c Release`. The test host disables usage reporting automatically.
- Update the API baseline and affected consumer documentation together with API changes.
- See CONTRIBUTING.md for packaging validation.
- Preserve the final locked admission check and caller ownership of returned responses.
