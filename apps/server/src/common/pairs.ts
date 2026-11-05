export function userPairKey(firstUserId: string, secondUserId: string): string {
  return [firstUserId, secondUserId].sort((left, right) =>
    left.localeCompare(right),
  ).join(':');
}
