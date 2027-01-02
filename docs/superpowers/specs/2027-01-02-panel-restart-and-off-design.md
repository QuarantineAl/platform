# Panel: restart any app, and turn your own apps off and on

Status: approved by the owner on 2027-01-02. Built up to dev; prod waits.

## Why

On the panel, a tool such as SearXNG can be turned off and on. An
organization's own app can't: the page says its deploys decide. The owner
looked for the button, and a broken or unused app is a normal reason to want
it. Nothing on the panel restarts anything either.

## Part 1: Restart

- New server operation `app.restart {app}`, for panels of level `manage`, and
  `quarantine app restart <app>` for a shell.
- It restarts the app's containers as they are: same version, same settings.
  Git and the manifest don't change, and no deploy has to know.
- For apps of both catalogs, also Garage. Not for Traefik, Postgres, Zitadel,
  the runner, the panel, SigNoz and the VPN.
- Refused while the app is off (`changed`), and while a deploy or `start` runs
  on the server (`busy`).
- On prod, type the app's name first. It goes into the history.

## Part 2: Off and on for your own apps

- The same words and the same path as for tools: Turn off, Turn on, through
  git, with steps, Undo and history.
- A tool that is off leaves the manifest. An own app stays in it, with one new
  line, because its next deploy would add a missing app again:

  ```yaml
  apps:
    - name: billing
      version: dev
      stopped: true
  ```

- `start` stops a stopped app's containers and doesn't start or set up
  anything for it. The watchdog doesn't bring it back.
- `app deploy` of a stopped app starts nothing, says so, and succeeds. Its
  image is built and tagged `dev` already, so Turn on runs the newest build.
  It doesn't wait for health or a URL. Tenants are their own installs and are
  still upgraded.
- Data, secrets, roles and the login stay.
- `quarantine app stop <app>` and `app start <app>` write the same line by
  hand, for organizations without the GitHub connection.
- Status reports `stopped: true`, and `wanted: false`. An older panel shows
  the app as off, without a button. A newer panel with an older server shows
  the text it shows today.
- An own app that was never deployed here can't be turned on: its first deploy
  does that.
- Turning anything off on prod asks for its own name, no longer for `prod`.

## Other ways

- **Stop the containers only.** No git, no deploy. The next platform deploy
  would start the app again, and nobody could see who stopped it.
- **Take the app out of the manifest, as for tools.** Its next deploy adds it
  again, so it would come back by itself.
- **Start and stop single containers.** An app with half of its containers is
  broken in ways the page can't explain.

## Main risk

`app deploy` is shared by all apps. It changes only for an app with
`stopped: true`; the tests pin the other path to the exact same Docker call.
First tried on a dev server with one app.
