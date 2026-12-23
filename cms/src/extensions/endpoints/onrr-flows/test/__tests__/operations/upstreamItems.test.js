import { jest } from '@jest/globals';

// Mock the Directus SDK: createDirectus(...).with(...).with(...).request(...)
const mockRequest = jest.fn();
const client = { with: jest.fn(() => client), request: mockRequest };

jest.unstable_mockModule('@directus/sdk', () => ({
    createDirectus: jest.fn(() => client),
    rest: jest.fn(),
    staticToken: jest.fn(),
    readItem: jest.fn((collection, item) => ({ op: 'readItem', collection, item })),
    createItem: jest.fn((collection, data) => ({ op: 'createItem', collection, data })),
}));

jest.unstable_mockModule('../../../src/utils', () => ({
    logger: { error: jest.fn(), warn: jest.fn(), info: jest.fn() },
}));

const { isAllowedCollection, getUpstreamItem, createUpstreamItem } =
    await import('../../../src/operations/upstream/upstreamItems');
const { readItem, createItem } = await import('@directus/sdk');

beforeEach(() => jest.clearAllMocks());

describe('isAllowedCollection', () => {
    it.each(['pages', 'announcements', 'rulemakings', 'press_releases', 'content_blocks'])(
        'allows content collection %j',
        (collection) => expect(isAllowedCollection(collection)).toBe(true),
    );

    it.each(['directus_users', 'directus_roles', 'directus_permissions', 'directus_sessions', 'directus_settings'])(
        'rejects system collection %j',
        (collection) => expect(isAllowedCollection(collection)).toBe(false),
    );

    it.each([[''], [undefined], [null], [123], [{}]])(
        'rejects non-string / empty input %j',
        (collection) => expect(isAllowedCollection(collection)).toBe(false),
    );
});

describe('getUpstreamItem', () => {
    it('reads the item through the SDK and returns it unwrapped', async () => {
        const item = { id: 'abc', title: 'x' };
        mockRequest.mockResolvedValueOnce(item);

        const result = await getUpstreamItem('pages', 'abc');

        expect(readItem).toHaveBeenCalledWith('pages', 'abc');
        expect(result).toBe(item);
    });

    it('wraps SDK errors so they surface as a handled failure', async () => {
        mockRequest.mockRejectedValueOnce(new Error('upstream 500'));
        await expect(getUpstreamItem('pages', 'abc')).rejects.toThrow('Error in getUpstreamItem');
    });
});

describe('createUpstreamItem', () => {
    it('creates the item through the SDK and returns it unwrapped', async () => {
        const created = { id: 'new' };
        const payload = { title: 'y' };
        mockRequest.mockResolvedValueOnce(created);

        const result = await createUpstreamItem('announcements', payload);

        expect(createItem).toHaveBeenCalledWith('announcements', payload);
        expect(result).toBe(created);
    });

    it('wraps SDK errors so they surface as a handled failure', async () => {
        mockRequest.mockRejectedValueOnce(new Error('upstream 500'));
        await expect(createUpstreamItem('announcements', {})).rejects.toThrow('Error in createUpstreamItem');
    });
});
