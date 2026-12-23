import { jest } from '@jest/globals';

// Mock the server-side upstream operations; keep the real guard semantics.
const getUpstreamItem = jest.fn();
const createUpstreamItem = jest.fn();
jest.unstable_mockModule('../../../src/operations/upstream/upstreamItems', () => ({
    getUpstreamItem,
    createUpstreamItem,
    isAllowedCollection: (c) => typeof c === 'string' && c.length > 0 && !c.startsWith('directus_'),
}));

// Stub out the rest of index.js's dependencies so we can register the routes
// without a real Directus/Express app. The authorize middleware is replaced by
// a pass-through; its own behaviour is covered by authorize.test.js.
jest.unstable_mockModule('../../../src/services/pagesFlow', () => ({ runPages: jest.fn() }));
jest.unstable_mockModule('../../../src/services/filesFlow', () => ({ runFiles: jest.fn() }));
jest.unstable_mockModule('../../../src/utils/authorize', () => ({
    createAuthorize: () => (req, res, next) => next(),
    parseAllowedRoles: () => ['Admin'],
    requireUuidParam: () => (req, res, next) => next(),
}));
jest.unstable_mockModule('../../../src/utils/logger', () => ({
    logger: { error: jest.fn(), warn: jest.fn(), info: jest.fn() },
}));

const registerEndpoint = (await import('../../../src/index')).default;

// A minimal router that records the final handler registered per method+path.
const makeRouter = () => {
    const routes = { get: {}, post: {} };
    const router = {
        use: jest.fn(),
        get: jest.fn((path, ...handlers) => { routes.get[path] = handlers[handlers.length - 1]; }),
        post: jest.fn((path, ...handlers) => { routes.post[path] = handlers[handlers.length - 1]; }),
    };
    return { router, routes };
};

const mockRes = () => {
    const res = {};
    res.status = jest.fn(() => res);
    res.json = jest.fn(() => res);
    return res;
};

let routes;
beforeAll(() => {
    const { router, routes: captured } = makeRouter();
    routes = captured;
    registerEndpoint(router, { env: { ONRR_FLOWS_ALLOWED_ROLES: 'Admin' }, database: {} });
});

beforeEach(() => jest.clearAllMocks());

describe('GET /upstream/items/:collection/:item', () => {
    const handler = () => routes.get['/upstream/items/:collection/:item'];

    it('is registered', () => {
        expect(typeof handler()).toBe('function');
    });

    it('returns { data: <item> } for an allowed collection', async () => {
        const item = { id: 'abc', title: 'x' };
        getUpstreamItem.mockResolvedValueOnce(item);
        const res = mockRes();
        const next = jest.fn();

        await handler()({ params: { collection: 'pages', item: 'abc' } }, res, next);

        expect(getUpstreamItem).toHaveBeenCalledWith('pages', 'abc');
        expect(res.json).toHaveBeenCalledWith({ data: item });
        expect(next).not.toHaveBeenCalled();
    });

    it('rejects a directus_* system collection with 400 and never calls upstream', async () => {
        const res = mockRes();
        const next = jest.fn();

        await handler()({ params: { collection: 'directus_users', item: 'abc' } }, res, next);

        expect(res.status).toHaveBeenCalledWith(400);
        expect(res.json.mock.calls[0][0].errors[0].extensions.code).toBe('INVALID_PAYLOAD');
        expect(getUpstreamItem).not.toHaveBeenCalled();
        expect(next).not.toHaveBeenCalled();
    });

    it('passes upstream errors to next()', async () => {
        const err = new Error('boom');
        getUpstreamItem.mockRejectedValueOnce(err);
        const res = mockRes();
        const next = jest.fn();

        await handler()({ params: { collection: 'pages', item: 'abc' } }, res, next);

        expect(next).toHaveBeenCalledWith(err);
    });
});

describe('POST /upstream/items/:collection', () => {
    const handler = () => routes.post['/upstream/items/:collection'];

    it('is registered', () => {
        expect(typeof handler()).toBe('function');
    });

    it('creates from req.body and returns { data: <item> } for an allowed collection', async () => {
        const created = { id: 'new' };
        const body = { title: 'y' };
        createUpstreamItem.mockResolvedValueOnce(created);
        const res = mockRes();
        const next = jest.fn();

        await handler()({ params: { collection: 'announcements' }, body }, res, next);

        expect(createUpstreamItem).toHaveBeenCalledWith('announcements', body);
        expect(res.json).toHaveBeenCalledWith({ data: created });
        expect(next).not.toHaveBeenCalled();
    });

    it('rejects a directus_* system collection with 400 and never calls upstream', async () => {
        const res = mockRes();
        const next = jest.fn();

        await handler()({ params: { collection: 'directus_roles' }, body: {} }, res, next);

        expect(res.status).toHaveBeenCalledWith(400);
        expect(res.json.mock.calls[0][0].errors[0].extensions.code).toBe('INVALID_PAYLOAD');
        expect(createUpstreamItem).not.toHaveBeenCalled();
        expect(next).not.toHaveBeenCalled();
    });

    it('passes upstream errors to next()', async () => {
        const err = new Error('boom');
        createUpstreamItem.mockRejectedValueOnce(err);
        const res = mockRes();
        const next = jest.fn();

        await handler()({ params: { collection: 'announcements' }, body: {} }, res, next);

        expect(next).toHaveBeenCalledWith(err);
    });
});
