import { ARMS } from "./pi_workloads.mjs";

const round = value => Math.round(value * 1000) / 1000;
const median = values => {
  const sorted = [...values].sort((a, b) => a - b);
  const middle = sorted.length >> 1;
  return sorted.length % 2 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2;
};
const spread = values => ({ median: round(median(values)), min: round(Math.min(...values)), max: round(Math.max(...values)) });

export function scheduleFor(reps, workloads, arms = ARMS) {
  if (!Number.isInteger(reps) || reps < 1 || reps % arms.length !== 0) throw new RangeError("reps must be a positive multiple of the arm count " + arms.length);
  const order = [];
  for (let rep = 0; rep < reps; rep++) {
    workloads.forEach((workload, index) => {
      const shift = (rep + index) % arms.length;
      order.push({ rep, workload, arms: [...arms.slice(shift), ...arms.slice(0, shift)] });
    });
  }
  return order;
}

export { median, round, spread };
