# Nucleus brand architecture

## Invariant

Nucleus names the underlying technology platform. Each product explains
what its audience can do with it. Keep public positioning independent of
implementation identifiers and the engineering sequence.

| Name | Intended meaning | Status |
| --- | --- | --- |
| Nucleus | Native application and graphics platform | Existing platform name |
| NuComp | Standalone Linux Wayland compositor | Working name only |
| Nucleus Shell | Replaceable first-party desktop UI and default companion to the compositor | Descriptive name for the existing shell |
| Nucleus SDK | Supported developer interfaces, tools and documentation | Existing SDK identity |
| Nucleus Engine | Real-time engine for games and applications | Longer-term commercial product direction |

## Naming decision

Use **NuComp** in proposals and `nucomp` as the candidate command spelling.
Keep current commands in executable examples, troubleshooting and installation
instructions. Describe the user experience as a Linux desktop powered by
Nucleus. Identify the compositor, shell and session separately when their
distinction helps users understand behavior or report a problem.

Before adopting a name, record the decision owner, intended scope, review
of existing software and distribution names, command collisions, search
discoverability, domain and account availability, pronunciation and relevant
trademark review. Record the approved spelling or choose another candidate.
No availability or clearance is claimed here.

A public name can stand alone. Any change to installed identifiers needs
a separate technical decision under the [product identity contract](../architecture/nucleus-runtime-architecture.md#product-identity).
Account for session selection, packages, services, paths, persisted state,
tooling and existing installations together. This proposal reserves no
identifier and creates no executable alias.
