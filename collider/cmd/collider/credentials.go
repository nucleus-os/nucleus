package main

import "os"

// credentials are the secrets a caller hands Collider in its environment.
// Collider takes them out of the environment as it starts, so no process it
// starts inherits one: an action, a lane, a developer tool and an
// application alike. A recipe that hands a tool its caller's environment
// hands it none of them. Each variable is read here and nowhere else.
type credentials struct {
	// registry writes the product store: COLLIDER_REGISTRY_TOKEN.
	registry string
	// coverage reads the jobs of the run: COLLIDER_COVERAGE_TOKEN.
	coverage string
	// runtime reads and writes the running job's artifacts:
	// ACTIONS_RUNTIME_TOKEN.
	runtime string
	// identity requests the job's OIDC token, which signs what the job
	// publishes: ACTIONS_ID_TOKEN_REQUEST_TOKEN.
	identity string
	// github reads hosted runs and their traces: GH_TOKEN, then GITHUB_TOKEN.
	github string
}

// secrets holds the caller's credentials. Its initializer runs before main,
// and so before Collider starts any process.
var secrets = takeCredentials()

// takeCredentials reads each credential and removes its variable from the
// environment. Where several variables carry one credential, the first that
// is set wins and all of them leave.
func takeCredentials() credentials {
	take := func(names ...string) string {
		value := ""
		for _, name := range names {
			if value == "" {
				value = os.Getenv(name)
			}
			os.Unsetenv(name)
		}
		return value
	}
	return credentials{
		registry: take("COLLIDER_REGISTRY_TOKEN"),
		coverage: take("COLLIDER_COVERAGE_TOKEN"),
		runtime:  take("ACTIONS_RUNTIME_TOKEN"),
		identity: take("ACTIONS_ID_TOKEN_REQUEST_TOKEN"),
		github:   take("GH_TOKEN", "GITHUB_TOKEN"),
	}
}
