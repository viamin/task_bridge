# TaskBridge

Creates tasks in your productivity apps from items in other services

Originally created to help me sync my Omnifocus tasks to [reclaim.ai](https://reclaim.ai) (which will schedule those tasks using calendar events.) But Omnifocus won't sync directly to reclaim.ai, so I have to sync to an intermediary service, in this case, Google Tasks. But then I thought, what other things would I like to be able to schedule on my calendar automatically? What about Github issues? What about articles I've saved on Instapaper? There are lots of things I would like to see on that calendar (and maybe find out I'm trying to do too many things for the time I have...) So TaskBridge was born. TaskBridge will take a set of services, look for items to sync, and sync them according to tags and labels. For example, if you add a "Omnifocus" label to a Github issue, that will tell TaskBridge to sync that issue to Omnifocus (it will try to find a project matching the Github project name, and add a "Github" tag in Omnifocus.) If you add "Google Tasks" tag to an Omnifocus task, TaskBridge will sync that task from Omnifocus to Google Tasks. Depending on the capabilities of the service, you may also be able to sync the completion state and notes between services.

Run `bundle install` to install dependencies. You may need an account for some of the services to work. Check below for requirements for each service you want to use.

## Configuration

Run `bin/rails task_bridge:sync -- --help` to see available command line options. Many command line default settings can be configured in the `config/settings.yml` file.

The command line option will take precedence over the settings in the configuration file.

## OmniFocus Setup

TaskBridge supports both the local Mac app and OmniFocus for the Web. If you run the hosted/web path, set the `omnifocus_web_*` settings in `config/settings.yml` or via your environment. Otherwise, OmniFocus needs to be installed on the computer you're running this script on so AppleScript can talk to it.

You'll need to create a "TaskBridge" tag in OmniFocus for sync to work. Additionally, each service you want to sync with OmniFocus requires a matching tag to be created. TaskBridge will not create the tags for you.

Supported services and their tags:

| Service | Tag
|---------|-----
| Asana | Asana
| Github | Github
| Google Tasks | Google Tasks
| Instapaper | Instapaper
| Reclaim.ai | Reclaim
| Apple Reminders | Reminders

For OmniFocus for the Web, use the same `TaskBridge` tag setup in the web-backed OmniFocus database. The backend will use your Omni account credentials to connect to the OmniFocus web service.

If you forget to add a task for a service, strange things might happen, like duplicate tasks being created. Make sure you have the tags created before you run the script.

### Date tags

An OmniFocus task can carry a date tag, and TaskBridge resolves it into a scheduling window (a defer date and a due date) for the services it syncs the task to. Each service receives the fields it supports: Reclaim gets the defer date (`snoozeUntil`) and the due date, Asana gets the due date (`due_on`), and Google Tasks gets the due date as a plain date.

TaskBridge resolves the tags on the OmniFocus task itself, so the window travels with that task to the services it syncs to. The tags are read from the OmniFocus task, so they resolve the same way with the local Mac app and with OmniFocus for the Web. The services that sync one way from the primary (Reclaim, Google Tasks) take the primary's item as the source, so the window always reaches them when OmniFocus is the primary service. Asana syncs both ways and the newer of the two items wins, so the window reaches Asana when the OmniFocus task is the newer of the pair. With another service as the primary one, TaskBridge copies that service's items into OmniFocus, and the date tags of the OmniFocus task do not change the schedule: the resolved dates stay on the OmniFocus task, as the defer and due dates it carries itself.

The supported tags are:

| Tag | Resolves to |
|-----|-------------|
| `Today`, `Tomorrow` | the entire calendar day |
| `This Week`, `Next Week` | Monday through Friday of that calendar week |
| `This Month`, `Next Month` | the entire calendar month |
| `Monday` … `Sunday` | the next occurrence of that weekday, today included |
| `01 - January` … `12 - December` | that month of the current year, or of the next year once it has passed |

A weekday tag covers the next occurrence of that weekday, today included, so `Wednesday` means today on a Wednesday and the coming Wednesday on any other day. A month tag covers that month of the current year, or of the next year once that month has passed, so `01 - January` means January of this year until January is over and January of next year afterwards.

A window is a calendar range in TaskBridge's time zone: it starts at midnight on the first day of the range and ends at the last instant of its last day, so a `Next Week` tag schedules the task from Monday 00:00:00 through Friday 23:59:59.999999 of the following calendar week. These are calendar ranges rather than rolling windows, and they are resolved again on every sync, so `Today` always means the current day and `Next Week` always means the Monday through Friday of the following calendar week. `This Week` covers the Monday through Friday of the calendar week that contains today, so on a weekend it covers days that have already passed.

A defer date or a due date that the task already carries always wins; a date tag only fills in the date the task is missing. The tag fills that missing field even when the date the task carries lies outside the tag's range, so a task with a defer date a week from today and a `Today` tag ends up with a due date before its defer date — move the defer date into the tag's range, or drop the tag, when that is not what you want. When a task carries several date tags, they resolve to the overlapping part of their ranges. When those ranges do not overlap, TaskBridge reports the conflict on the standard error channel, syncs the task without the tag-derived dates, and keeps the tags and the dates the task already had. A weekday tag always points at that weekday's next occurrence, so `This Week` together with `Monday` on a Wednesday points at next week's Monday and the two tags do not overlap.

Date-like tags outside the list above, such as `This Weekend`, `This Quarter`, `This Year` or `Someday`, stay ordinary tags and never change the dates. `This Weekend` is not one of the relative tags TaskBridge resolves, so a single weekend day is scheduled with the `Saturday` or `Sunday` weekday tag; a task carrying both of those weekdays has no day in common, so it is reported as a conflict. See [docs/omnifocus-date-tags.md](docs/omnifocus-date-tags.md) for the full contract.

With `debug` enabled in `config/settings.yml`, TaskBridge reports the window that each task's date tags resolved to.

## Github Setup

TaskBridge will sync issues and PRs that are assigned to you or that have a label matching what is configured in the `tags` setting. Issues created in Omnifocus will have the "Github" tag applied.

This script will connect to Github using an OAuth token that is created when running for the first time. You'll be prompted with a URL to go to and a code to enter. Enter the code into the URL and you will be logged in.

TaskBridge will only sync tasks from repositories you configure in the `github.repositories` setting.

## Reclaim.ai Setup

[reclaim.ai](https://reclaim.ai) doesn't currently have an official external API, so this is a bit of a hack. You will need to copy the access token out of the cookie in your browser to authenticate this.

## Google Tasks Setup

Add Google Tasks as an API at [https://console.developers.google.com](https://console.developers.google.com)

Create credentials for OAuth client - you can add your Google account as a test account here

Download the JSON credentials to `google_api_client_credentials.json` (or whatever you want, just adjust your `.env` to match)

Run the script and follow the instructions to get an auth token
By default the token will be saved to `~/.config/google/credentials.yaml` - copy it to the script directory or update your `.env` to point to the credentials file. You can use multiple credentials files for different Google accounts, if you desire.

## Running automatically (on a Mac)

Scripts are included to run this automatically on a Mac, assuming you have `ruby` installed.

The included launchd plist will run the sync script once an hour between 7am and 10pm daily

* Update the `WorkingDirectory` value in `com.github.viamin.task_bridge.plist` to point to the script directory on your computer
* `cp com.github.viamin.task_bridge.plist ~/Library/LaunchAgents/`
* May need to remove the old one first `launchctl remove com.github.viamin.task_bridge`
* `launchctl load -w ~/Library/LaunchAgents/com.github.viamin.task_bridge.plist`

To run the cleanup task:

* Update the `WorkingDirectory` value in `com.github.viamin.task_bridge.cleanup.plist` to point to the script directory on your computer
* `cp com.github.viamin.task_bridge.cleanup.plist ~/Library/LaunchAgents/`
* May need to remove the old one first `launchctl remove com.github.viamin.task_bridge.cleanup`
* `launchctl load -w ~/Library/LaunchAgents/com.github.viamin.task_bridge.cleanup.plist`
