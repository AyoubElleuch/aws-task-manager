import { type DynamoDBDocumentClient, GetCommand } from "@aws-sdk/lib-dynamodb";

export async function getProject(
  db: DynamoDBDocumentClient,
  projectsTable: string,
  userId: string,
  projectId: string,
) {
  const owned = await db.send(new GetCommand({
    TableName: projectsTable,
    Key: { userId, projectId },
    ConsistentRead: true,
  }));
  if (owned.Item) return owned.Item;

  const membersTable = process.env.PROJECT_MEMBERS_TABLE;
  if (!membersTable) throw new Error("PROJECT_MEMBERS_TABLE is missing");

  const membership = await db.send(new GetCommand({
    TableName: membersTable,
    Key: { projectId, userId },
    ConsistentRead: true,
  }));
  const member = membership.Item;
  if (
    !member ||
    member.role !== "member" ||
    typeof member.ownerId !== "string" ||
    !member.ownerId.trim() ||
    member.ownerId === userId
  ) return undefined;

  const shared = await db.send(new GetCommand({
    TableName: projectsTable,
    Key: { userId: member.ownerId, projectId },
    ConsistentRead: true,
  }));
  return shared.Item;
}
