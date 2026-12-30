# App infrastructure

## Collaboration foundation

Collaboration will share individual projects. This first step adds two DynamoDB tables using the same on-demand billing and project tag as the existing tables:

| Table | Partition key | Sort key | Index | Purpose |
| --- | --- | --- | --- | --- |
| `aws-task-manager-project-members` | `projectId` | `userId` | `userId-index`: `userId`, `projectId` | Check membership, list a project's members, and list a user's shared projects. |
| `aws-task-manager-project-invitations` | `projectId` | `email` | `email-index`: `email`, `projectId` | Keep one invitation per project and recipient, list a project's invitations, and list invitations for an email address. |

Both indexes project the full item. Invitation records will use a normalized email address and an `expiresAt` number containing Unix time in seconds. DynamoDB TTL removes expired invitations in the background. The backend must also reject expired invitations because [TTL deletion is asynchronous](https://docs.aws.amazon.com/amazondynamodb/latest/developerguide/TTL.html).

The existing projects, milestones, tasks, users, authentication, and API routes stay unchanged. The projects, milestones, and tasks Lambdas now use `PROJECT_MEMBERS_TABLE` to check shared access. Existing owners keep their access without membership records, so no data migration is needed.

Membership records use an `ownerId` pointing to the project's existing `userId`, plus `role = "member"`. The backend first checks ownership, then reads membership consistently from the base table and loads the owner's project using `{ userId: ownerId, projectId }`. Missing or invalid memberships and deleted projects grant no access. Owners can rename and delete projects; members can read projects and manage milestones and tasks.

Project listing paginates both owned projects and the membership index, rechecks indexed memberships against current base-table records, and removes duplicates. Index entries alone never grant access. The API response keeps the existing project fields, including the owner's `userId`.

Fields such as `ownerId`, `role`, invitation metadata, and `expiresAt` are item data written by the backend. They do not need Terraform `attribute` blocks because they are not table or index keys.

## Deployment order

Apply the permission changes in `infra/bootstrap` before deploying `infra/app`. The deployment role can manage the two new tables and configure TTL only on the invitations table. The three data Lambdas can read individual membership records; only the projects Lambda can query `userId-index`. They cannot write memberships or access invitations yet.

Merge this infrastructure work and the later backend and frontend changes into `dev`, then merge the complete release into `main`. The app workflow applies Terraform when it is started manually on `main`.

## Next steps

1. Add member management and invitation creation, listing, acceptance, and revocation. Use verified account email for invitation acceptance, check expiry in code, and make acceptance atomic. Add membership and invitation cleanup when deleting a project; until then, records left for deleted projects cannot grant access and are excluded from project listing.
2. Add the Terraform Lambda configuration, table/index permissions, and authenticated API routes together with those handlers. Grant only the access each handler uses. Email delivery infrastructure can be added if invitation emails are introduced.
3. Add the frontend for shared projects, members, and invitations. Test owner and member access with separate accounts, including revocation, expired invitations, deletion, and the existing personal project workflow before release.
