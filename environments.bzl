"""The platform hostnames the apps talk to (docs/01-deappje/05-deployment.md,
"The apps", "Base URL"): the preview and live environments of the project
as `get_project` reports them. `//:environment` picks one at build time
(`preview` by default; apps.yaml passes `live` on main). A custom domain
later changes nothing an installed app relies on, since the platform
hostnames keep serving. The web client needs none of this: it is served
from the environment itself and talks to its own origin.

The platform moved every project's addresses off basable.com on
2026-12-29: a preview is `<words>.basable.dev` and live is
`<words>.basable.live`. An environment that was asleep then takes its new
name at its next deploy, which for this project's preview is the first
push of `dev` after 2026-10-31. The old preview name answers a browser
with a redirect, which an app's API calls do not follow, so the apps name
the new ones.
"""

ENVIRONMENTS = {
    "preview": "https://abandon-above-toss.basable.dev",
    # The live environment has no deployment yet (get_project shows no
    # live_url); this is the platform's hostname for it.
    "live": "https://abandon-above-toss.basable.live",
}

def base_url(environment):
    """The origin of an environment, with no trailing slash."""
    if environment not in ENVIRONMENTS:
        fail("unknown environment %r; one of %s" % (environment, sorted(ENVIRONMENTS)))
    return ENVIRONMENTS[environment]
