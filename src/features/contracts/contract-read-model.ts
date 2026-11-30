/**
 * FASE 2.8A.6.4.7 — CONTRACT SNAPSHOT
 *
 * Pure read-side normalization for frozen contract courses.
 *
 * This module never queries Supabase, the catalog, the clock or session state.
 * It only interprets data already returned by the read RPCs, so historical
 * contracts remain LEGACY: an empty `courses_snapshot` means the scalar course
 * snapshot in `contracts` is still the source of truth. No backfill and no
 * catalog lookup are performed here.
 */

export type ContractCourseModality = 'PRESENCIAL' | 'ONLINE' | 'HIBRIDO';

export interface ContractCourseSnapshot {
  position: number;
  course_id: string;
  course_code_snapshot: string | null;
  course_name_snapshot: string;
  course_workload_snapshot: number | null;
  course_modality_snapshot: ContractCourseModality | null;
}

export type ContractCourseDisplayMode = 'LEGACY' | 'SINGLE' | 'MULTIPLE';

export interface ContractDivergence {
  position: number | null;
  course_id: string | null;
  field:
    | 'presence'
    | 'course_id'
    | 'position'
    | 'course_code_snapshot'
    | 'course_name_snapshot'
    | 'course_workload_snapshot'
    | 'course_modality_snapshot';
  expected: string | number | null;
  actual: string | number | null;
}

export interface ContractReadModelPresentation {
  items: ContractCourseSnapshot[];
  item_count: number;
  courses: ContractCourseSnapshot[];
  course_display_mode: ContractCourseDisplayMode;
  course_summary: string;
  item_count_matches_courses: boolean;
  divergences: ContractDivergence[];
}

export interface ContractSnapshotPresentationInput {
  /** Frozen JSONB array from `contracts.courses_snapshot`. */
  courses_snapshot?: unknown;
  /** Rows from `list_contract_items(p_contract_id)`. */
  items?: unknown;
  /** Historical scalar snapshot from `contracts`. */
  course_name_snapshot?: string | null;
  course_workload_snapshot?: number | null;
  course_modality_snapshot?: unknown;
}

const MODALITIES: readonly string[] = ['PRESENCIAL', 'ONLINE', 'HIBRIDO'];
const UUID_PATTERN =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;
const MAX_POSITION = 2147483647;
const SNAPSHOT_KEYS = [
  'course_code_snapshot',
  'course_id',
  'course_modality_snapshot',
  'course_name_snapshot',
  'course_workload_snapshot',
  'position',
] as const;

const isRecord = (value: unknown): value is Record<string, unknown> =>
  typeof value === 'object' && value !== null && !Array.isArray(value);

/** Mirrors the SQL validator's exhaustive key set; no monetary field is ignored. */
const hasExactSnapshotKeys = (value: Record<string, unknown>): boolean => {
  const keys = Object.keys(value).sort();
  return (
    keys.length === SNAPSHOT_KEYS.length &&
    keys.every((key, index) => key === SNAPSHOT_KEYS[index])
  );
};

const asNullableString = (value: unknown): string | null => {
  if (value === null || value === undefined) return null;
  return typeof value === 'string' ? value : null;
};

const asPositiveInteger = (value: unknown): number | null => {
  if (
    typeof value !== 'number' ||
    !Number.isInteger(value) ||
    value < 1 ||
    value > MAX_POSITION
  ) {
    return null;
  }
  return value;
};

/**
 * Validates one element without coercing or repairing it. A malformed element
 * is reported as a divergence instead of being silently dropped or corrected.
 */
const toCourseSnapshot = (value: unknown): ContractCourseSnapshot | null => {
  if (!isRecord(value) || !hasExactSnapshotKeys(value)) return null;

  const position = asPositiveInteger(value.position);
  const courseId = asNullableString(value.course_id);
  const name = asNullableString(value.course_name_snapshot);

  if (
    position === null ||
    courseId === null ||
    !UUID_PATTERN.test(courseId) ||
    name === null ||
    name.trim() === ''
  ) {
    return null;
  }

  const code = asNullableString(value.course_code_snapshot);
  const workload = asPositiveInteger(value.course_workload_snapshot);
  const rawModality = asNullableString(value.course_modality_snapshot);
  const modality =
    rawModality !== null && MODALITIES.includes(rawModality)
      ? (rawModality as ContractCourseModality)
      : null;

  if (
    value.course_code_snapshot !== null &&
    value.course_code_snapshot !== undefined &&
    code === null
  ) {
    return null;
  }
  if (
    value.course_workload_snapshot !== null &&
    value.course_workload_snapshot !== undefined &&
    workload === null
  ) {
    return null;
  }
  if (
    value.course_modality_snapshot !== null &&
    value.course_modality_snapshot !== undefined &&
    (rawModality === null || !MODALITIES.includes(rawModality))
  ) {
    return null;
  }

  return {
    position,
    course_id: courseId,
    course_code_snapshot: code,
    course_name_snapshot: name,
    course_workload_snapshot: workload,
    course_modality_snapshot: modality,
  };
};

/**
 * Canonical order is always position, then course_id. SQL row order is never
 * trusted, and JSONB array order is normalized here before any comparison.
 */
const sortSnapshots = (values: ContractCourseSnapshot[]): ContractCourseSnapshot[] =>
  [...values].sort(
    (a, b) => a.position - b.position || a.course_id.localeCompare(b.course_id),
  );

const readArray = (value: unknown): unknown[] | null =>
  Array.isArray(value) ? value : null;

const keyOf = (value: ContractCourseSnapshot): string =>
  `${value.position}:${value.course_id}`;

const compareFields = (
  expected: ContractCourseSnapshot,
  actual: ContractCourseSnapshot,
): ContractDivergence[] => {
  const fields = [
    'course_id',
    'position',
    'course_code_snapshot',
    'course_name_snapshot',
    'course_workload_snapshot',
    'course_modality_snapshot',
  ] as const;

  return fields
    .filter((field) => expected[field] !== actual[field])
    .map((field) => ({
      position: expected.position,
      course_id: expected.course_id,
      field,
      expected: expected[field],
      actual: actual[field],
    }));
};

const detectDuplicates = (values: ContractCourseSnapshot[]): ContractDivergence[] => {
  const divergences: ContractDivergence[] = [];
  const positions = new Set<number>();
  const courseIds = new Set<string>();
  const reportedPositions = new Set<number>();
  const reportedCourseIds = new Set<string>();

  for (const value of values) {
    if (positions.has(value.position) && !reportedPositions.has(value.position)) {
      divergences.push({
        position: value.position,
        course_id: value.course_id,
        field: 'position',
        expected: value.position,
        actual: 'duplicate_position',
      });
      reportedPositions.add(value.position);
    }
    positions.add(value.position);

    if (courseIds.has(value.course_id) && !reportedCourseIds.has(value.course_id)) {
      divergences.push({
        position: value.position,
        course_id: value.course_id,
        field: 'course_id',
        expected: value.course_id,
        actual: 'duplicate_course_id',
      });
      reportedCourseIds.add(value.course_id);
    }
    courseIds.add(value.course_id);
  }

  return divergences;
};

const collectSnapshots = (
  values: unknown[],
  divergences: ContractDivergence[],
): ContractCourseSnapshot[] => {
  const collected: ContractCourseSnapshot[] = [];
  for (const value of values) {
    const parsed = toCourseSnapshot(value);
    if (parsed) {
      collected.push(parsed);
      continue;
    }
    divergences.push({
      position: isRecord(value) ? asPositiveInteger(value.position) : null,
      course_id: isRecord(value) ? asNullableString(value.course_id) : null,
      field: 'presence',
      expected: null,
      actual: 'invalid_snapshot_element',
    });
  }
  return sortSnapshots(collected);
};

const detectDivergences = (
  items: ContractCourseSnapshot[],
  courses: ContractCourseSnapshot[],
): ContractDivergence[] => {
  const divergences: ContractDivergence[] = [
    ...detectDuplicates(courses),
    ...detectDuplicates(items),
  ];
  // course_id is the stable identity; position is the deterministic display
  // order. Matching by either one lets us name the exact divergent field
  // instead of collapsing every change into a generic "presence" warning.
  const courseById = new Map(courses.map((course) => [course.course_id, course]));
  const courseByPosition = new Map(courses.map((course) => [course.position, course]));
  const matchedCourses = new Set<ContractCourseSnapshot>();

  for (const item of items) {
    const course = courseById.get(item.course_id) ?? courseByPosition.get(item.position);
    if (!course) {
      divergences.push({
        position: item.position,
        course_id: item.course_id,
        field: 'presence',
        expected: null,
        actual: keyOf(item),
      });
      continue;
    }
    matchedCourses.add(course);
    divergences.push(...compareFields(course, item));
  }

  for (const course of courses) {
    if (matchedCourses.has(course)) continue;
    divergences.push({
      position: course.position,
      course_id: course.course_id,
      field: 'presence',
      expected: keyOf(course),
      actual: null,
    });
  }

  return divergences;
};

/**
 * Builds the read-model presentation for one contract.
 *
 * LEGACY: no structured snapshot yet; the scalar course snapshot is shown.
 * SINGLE: one frozen course. MULTIPLE: N frozen courses, summarized as "N cursos".
 * Raw items and the frozen snapshot are never merged into a fake course list.
 */
export const normalizeContractSnapshotPresentation = (
  input: ContractSnapshotPresentationInput,
): ContractReadModelPresentation => {
  const rawCourses = readArray(input.courses_snapshot);
  const rawItems = readArray(input.items);
  const divergences: ContractDivergence[] = [];

  const invalidSnapshot =
    rawCourses === null && (input.courses_snapshot ?? null) !== null;
  if (invalidSnapshot) {
    divergences.push({
      position: null,
      course_id: null,
      field: 'presence',
      expected: null,
      actual: 'invalid_courses_snapshot',
    });
  }

  const courses = collectSnapshots(rawCourses ?? [], divergences);
  const items = collectSnapshots(rawItems ?? [], divergences);

  if (!invalidSnapshot) {
    divergences.push(...detectDivergences(items, courses));
  }

  const course_display_mode: ContractCourseDisplayMode =
    courses.length === 0 ? 'LEGACY' : courses.length === 1 ? 'SINGLE' : 'MULTIPLE';

  const scalarName = (input.course_name_snapshot ?? '').trim();
  const course_summary =
    course_display_mode === 'LEGACY'
      ? scalarName
      : course_display_mode === 'SINGLE'
        ? courses[0]!.course_name_snapshot
        : `${courses.length} cursos`;

  return {
    items,
    item_count: items.length,
    courses,
    course_display_mode,
    course_summary,
    item_count_matches_courses: items.length === courses.length && divergences.length === 0,
    divergences,
  };
};
