import { describe, expect, it, vi } from 'vitest';

import {
  normalizeContractSnapshotPresentation,
  type ContractCourseModality,
  type ContractCourseSnapshot,
} from './contract-read-model';

const UUID_A = '11111111-1111-4111-8111-111111111111';
const UUID_B = '22222222-2222-4222-8222-222222222222';
const UUID_C = '33333333-3333-4333-8333-333333333333';
const UUID_D = '44444444-4444-4444-8444-444444444444';
const UUID_E = '55555555-5555-4555-8555-555555555555';

const course = (
  position: number,
  course_id: string,
  name: string,
  overrides: Partial<ContractCourseSnapshot> = {},
): ContractCourseSnapshot => ({
  position,
  course_id,
  course_code_snapshot: `CUR-${position}`,
  course_name_snapshot: name,
  course_workload_snapshot: 100 + position,
  course_modality_snapshot: 'PRESENCIAL' as ContractCourseModality,
  ...overrides,
});

const legacyInput = {
  courses_snapshot: [],
  items: [],
  course_name_snapshot: 'CURSO HISTÓRICO',
  course_workload_snapshot: 120,
  course_modality_snapshot: 'PRESENCIAL',
};

describe('normalizeContractSnapshotPresentation', () => {
  it('1-2. keeps a LEGACY contract with an empty snapshot and its scalar course', () => {
    const result = normalizeContractSnapshotPresentation(legacyInput);

    expect(result.course_display_mode).toBe('LEGACY');
    expect(result.course_summary).toBe('CURSO HISTÓRICO');
    expect(result.courses).toEqual([]);
    expect(result.items).toEqual([]);
    expect(result.item_count).toBe(0);
    expect(result.item_count_matches_courses).toBe(true);
    expect(result.divergences).toEqual([]);
  });

  it('3. classifies one frozen course as SINGLE and summarizes by its frozen name', () => {
    const result = normalizeContractSnapshotPresentation({
      ...legacyInput,
      courses_snapshot: [course(1, UUID_A, 'CURSO CONGELADO')],
      items: [course(1, UUID_A, 'CURSO CONGELADO')],
    });

    expect(result.course_display_mode).toBe('SINGLE');
    expect(result.course_summary).toBe('CURSO CONGELADO');
    expect(result.item_count).toBe(1);
    expect(result.item_count_matches_courses).toBe(true);
  });

  it('4-5. classifies two and five courses as MULTIPLE with a count summary', () => {
    const two = [course(1, UUID_A, 'A'), course(2, UUID_B, 'B')];
    const five = [
      course(1, UUID_A, 'A'),
      course(2, UUID_B, 'B'),
      course(3, UUID_C, 'C'),
      course(4, UUID_D, 'D'),
      course(5, UUID_E, 'E'),
    ];

    for (const [entries, expected] of [
      [two, '2 cursos'],
      [five, '5 cursos'],
    ] as const) {
      const result = normalizeContractSnapshotPresentation({
        ...legacyInput,
        courses_snapshot: entries,
        items: entries,
      });
      expect(result.course_display_mode).toBe('MULTIPLE');
      expect(result.course_summary).toBe(expected);
      expect(result.course_display_mode).not.toBe('SINGLE');
      expect(result.item_count_matches_courses).toBe(true);
    }
  });

  it('6. sorts by position then course_id, ignoring SQL/JSONB insertion order', () => {
    const result = normalizeContractSnapshotPresentation({
      ...legacyInput,
      courses_snapshot: [
        course(3, UUID_C, 'C'),
        course(1, UUID_B, 'B2'),
        course(1, UUID_A, 'A1'),
      ],
      items: [
        course(1, UUID_B, 'B2'),
        course(3, UUID_C, 'C'),
        course(1, UUID_A, 'A1'),
      ],
    });

    expect(result.courses.map((c) => [c.position, c.course_id])).toEqual([
      [1, UUID_A],
      [1, UUID_B],
      [3, UUID_C],
    ]);
    expect(result.items.map((c) => [c.position, c.course_id])).toEqual([
      [1, UUID_A],
      [1, UUID_B],
      [3, UUID_C],
    ]);
  });

  it('7-8. detects duplicate positions and duplicate course_id as divergences', () => {
    const duplicatePosition = normalizeContractSnapshotPresentation({
      ...legacyInput,
      courses_snapshot: [course(1, UUID_A, 'A'), course(1, UUID_B, 'B')],
      items: [course(1, UUID_A, 'A'), course(2, UUID_B, 'B')],
    });
    expect(duplicatePosition.divergences.length).toBeGreaterThan(0);
    expect(duplicatePosition.item_count_matches_courses).toBe(false);

    const duplicateCourse = normalizeContractSnapshotPresentation({
      ...legacyInput,
      courses_snapshot: [course(1, UUID_A, 'A'), course(2, UUID_A, 'A2')],
      items: [course(1, UUID_A, 'A'), course(3, UUID_A, 'A2')],
    });
    expect(duplicateCourse.divergences.length).toBeGreaterThan(0);
    expect(duplicateCourse.item_count_matches_courses).toBe(false);
  });

  it('9. reports invalid JSONB shape without throwing or inventing courses', () => {
    const result = normalizeContractSnapshotPresentation({
      ...legacyInput,
      courses_snapshot: { position: 1 },
      items: [],
    });

    expect(result.courses).toEqual([]);
    expect(result.course_display_mode).toBe('LEGACY');
    expect(result.divergences).toEqual([
      expect.objectContaining({ actual: 'invalid_courses_snapshot' }),
    ]);
  });

  it('10-12. rejects blank name, invalid workload and invalid modality without repairing them', () => {
    const invalid = [
      { position: 1, course_id: UUID_A, course_name_snapshot: '   ' },
      { position: 2, course_id: UUID_B, course_name_snapshot: 'B', course_workload_snapshot: 0 },
      {
        position: 3,
        course_id: UUID_C,
        course_name_snapshot: 'C',
        course_modality_snapshot: 'EAD',
      },
    ];

    const result = normalizeContractSnapshotPresentation({
      ...legacyInput,
      courses_snapshot: invalid,
      items: [],
    });

    expect(result.courses).toEqual([]);
    expect(result.course_display_mode).toBe('LEGACY');
    expect(result.divergences.length).toBeGreaterThan(0);
    expect(result.item_count_matches_courses).toBe(false);
  });

  it('13. exposes every differing field between Contract Items and the frozen snapshot', () => {
    const result = normalizeContractSnapshotPresentation({
      ...legacyInput,
      courses_snapshot: [course(1, UUID_A, 'CONGELADO', { course_workload_snapshot: 120 })],
      items: [
        course(1, UUID_A, 'CATÁLOGO ATUAL', {
          course_workload_snapshot: 999,
          course_modality_snapshot: 'ONLINE',
        }),
      ],
    });

    expect(result.divergences.map((d) => d.field)).toEqual(
      expect.arrayContaining(['course_name_snapshot', 'course_workload_snapshot', 'course_modality_snapshot']),
    );
    expect(result.divergences.every((d) => d.expected !== undefined && d.actual !== undefined)).toBe(true);
    expect(result.courses[0]!.course_name_snapshot).toBe('CONGELADO');
    expect(result.items[0]!.course_name_snapshot).toBe('CATÁLOGO ATUAL');
    expect(result.item_count_matches_courses).toBe(false);
  });

  it('14-15. never reads a live catalog, network or external state', () => {
    const fetchSpy = vi.spyOn(globalThis, 'fetch');
    const result = normalizeContractSnapshotPresentation({
      ...legacyInput,
      courses_snapshot: [course(1, UUID_A, 'CONGELADO')],
      items: [course(1, UUID_A, 'CONGELADO')],
    });

    expect(fetchSpy).not.toHaveBeenCalled();
    expect(result.courses[0]!.course_name_snapshot).toBe('CONGELADO');
    fetchSpy.mockRestore();
  });

  it('preserves nullable snapshot fields and rejects malformed UUIDs', () => {
    const result = normalizeContractSnapshotPresentation({
      ...legacyInput,
      courses_snapshot: [
        course(1, UUID_A, 'A', {
          course_code_snapshot: null,
          course_workload_snapshot: null,
          course_modality_snapshot: null,
        }),
        { ...course(2, UUID_B, 'B'), course_id: 'NOT-A-UUID' },
      ],
      items: [
        course(1, UUID_A, 'A', {
          course_code_snapshot: null,
          course_workload_snapshot: null,
          course_modality_snapshot: null,
        }),
      ],
    });

    expect(result.courses).toHaveLength(1);
    expect(result.courses[0]).toMatchObject({
      course_code_snapshot: null,
      course_workload_snapshot: null,
      course_modality_snapshot: null,
    });
    expect(result.divergences.length).toBeGreaterThan(0);
  });

  it('16. rejects unexpected monetary keys instead of silently ignoring them', () => {
    const result = normalizeContractSnapshotPresentation({
      ...legacyInput,
      courses_snapshot: [{ ...course(1, UUID_A, 'A'), price: 10 }],
      items: [course(1, UUID_A, 'A')],
    });

    expect(result.courses).toEqual([]);
    expect(result.divergences).toEqual(
      expect.arrayContaining([
        expect.objectContaining({ actual: 'invalid_snapshot_element' }),
      ]),
    );
    expect(result.item_count_matches_courses).toBe(false);
  });

  it('17. names a divergent position instead of collapsing it into presence', () => {
    const result = normalizeContractSnapshotPresentation({
      ...legacyInput,
      courses_snapshot: [course(1, UUID_A, 'A')],
      items: [course(2, UUID_A, 'A')],
    });

    expect(result.divergences.map((d) => d.field)).toContain('position');
    expect(result.item_count_matches_courses).toBe(false);
  });

  it('18. names a divergent course_id instead of collapsing it into presence', () => {
    const result = normalizeContractSnapshotPresentation({
      ...legacyInput,
      courses_snapshot: [course(1, UUID_A, 'A')],
      items: [course(1, UUID_B, 'A')],
    });

    expect(result.divergences.map((d) => d.field)).toContain('course_id');
    expect(result.item_count_matches_courses).toBe(false);
  });

  it('19. accepts unique non-contiguous positions as canonically ordered', () => {
    const entries = [course(1, UUID_A, 'A'), course(3, UUID_B, 'B')];
    const result = normalizeContractSnapshotPresentation({
      ...legacyInput,
      courses_snapshot: entries,
      items: entries,
    });

    expect(result.courses.map((c) => c.position)).toEqual([1, 3]);
    expect(result.item_count_matches_courses).toBe(true);
  });

  it('20. rejects positions above the SQL int4 upper bound', () => {
    const result = normalizeContractSnapshotPresentation({
      ...legacyInput,
      courses_snapshot: [course(1, UUID_A, 'A', { position: 2147483648 })],
      items: [],
    });

    expect(result.courses).toEqual([]);
    expect(result.item_count_matches_courses).toBe(false);
  });
});
