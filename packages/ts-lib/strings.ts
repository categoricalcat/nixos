export const stripTrailingSlashes = (value: string, minLength = 0): string => {
  let end = value.length;
  while (end > minLength && value[end - 1] === "/") end -= 1;
  return value.slice(0, end);
};

export const stripLeadingSlashes = (value: string): string => {
  let start = 0;
  while (start < value.length && value[start] === "/") start += 1;
  return value.slice(start);
};

export const compareCodeUnit = (left: string, right: string): number => {
  if (left < right) return -1;
  if (left > right) return 1;
  return 0;
};
