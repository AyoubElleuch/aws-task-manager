# API

Base URL: the `api_base_url` Terraform output in `infra/app`.

## Auth

Everything except `/health` needs a Cognito access token. Sign in through Amplify and send:

```http
Authorization: Bearer <access-token>
```

Use the access token with the `aws.cognito.signin.user.admin` scope. The API gets your user ID from the token. Owners have full access to their projects. Users with a `member` record can read a shared project and create, read, update, and delete its milestones and tasks. Only the owner can rename or delete the project.

Membership is checked from the current table record on each request. Existing owners do not need membership records. Invitation and member-management endpoints are not available yet.

## Endpoints

| Request | What it does |
| --- | --- |
| `GET /health` | Returns `{"status":"ok"}` |
| `GET /me` | Returns your user ID as `{"sub":"..."}` |
| `GET /projects` | List your owned and shared projects |
| `GET /projects?projectId=<id>` | Get one project |
| `POST /projects` | Create a project |
| `PATCH /projects?projectId=<id>` | Rename a project |
| `DELETE /projects?projectId=<id>` | Delete a project |
| `GET /milestones?projectId=<id>` | List milestones |
| `GET /milestones?projectId=<id>&milestoneId=<id>` | Get one milestone |
| `POST /milestones?projectId=<id>` | Create a milestone |
| `PATCH /milestones?projectId=<id>&milestoneId=<id>` | Update a milestone's name and completion |
| `DELETE /milestones?projectId=<id>&milestoneId=<id>` | Delete a milestone |
| `GET /tasks?projectId=<id>&milestoneId=<id>` | List tasks |
| `GET /tasks?projectId=<id>&milestoneId=<id>&taskId=<id>` | Get one task |
| `POST /tasks?projectId=<id>&milestoneId=<id>` | Create a task |
| `PATCH /tasks?projectId=<id>&milestoneId=<id>&taskId=<id>` | Update a task's name and completion |
| `DELETE /tasks?projectId=<id>&milestoneId=<id>&taskId=<id>` | Delete a task |

Replace `<id>` with the actual ID. Creating or renaming a project uses:

```json
{"name":"Write the README"}
```

For tasks and milestones, both `POST` and `PATCH` include a boolean `completed` field:

```json
{"name":"Write the README","completed":false}
```

Task and milestone requests with a missing or non-boolean `completed` value return `400` before any mutation.

The frontend creates tasks and milestones with `completed: false`. To rename one without changing its own completion value, send its current `completed` value along with the new name.

Send `Content-Type: application/json`. Names are trimmed and can't be empty. The API generates IDs when creating items.

Lists come back under `projects`, `milestones`, or `tasks`. Getting or updating one item returns it under `project`, `milestone`, or `task`. Creation returns the new item directly with `201`; the other successful requests return `200`. Task and milestone items include their `completed` value.

Deleting a project also deletes its milestones and tasks. Deleting a milestone also deletes its tasks.

## Completion

- Creating, updating, or deleting a task recalculates its milestone's completion. The milestone is complete only when it has at least one task and every task has `completed: true`.
- An incomplete task makes the milestone incomplete. Deleting the last task also makes it incomplete.
- Updating a milestone with `completed: true` marks all its tasks complete. Updating it with `completed: false` leaves its tasks unchanged.
- An empty milestone can be marked complete manually.

The API saves these related changes in the backend. Fetch the related tasks or milestones again to read their updated completion values.

## Errors

`400` means a bad request, `401` or `403` means an auth issue, and `404` means the item wasn't found or you don't have the required project access. Project rename and deletion return `404` for non-owners, including members. Milestone and task creation can also return `409` if the generated storage key already exists.

Handler errors return a message, like `{"message":"Project not found"}`.
