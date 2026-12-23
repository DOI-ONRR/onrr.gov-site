import { logger } from "./utils/logger";
import { createAuthorize, parseAllowedRoles, requireUuidParam } from "./utils/authorize";
import { runPages } from "./services/pagesFlow";
import { runFiles } from "./services/filesFlow";
import { getUpstreamItem, createUpstreamItem, isAllowedCollection } from "./operations/upstream/upstreamItems";

export default (router, { env, database }) => {
	// Only callers in an allowed role may push content upstream; see
	// utils/authorize.js. Configured per environment with
	// ONRR_FLOWS_ALLOWED_ROLES (comma-separated role names).
	const allowedRoles = parseAllowedRoles(env.ONRR_FLOWS_ALLOWED_ROLES ?? process.env.ONRR_FLOWS_ALLOWED_ROLES);
	if (allowedRoles.length === 0) {
		logger.warn('onrr-flows: ONRR_FLOWS_ALLOWED_ROLES is not set; every request to /onrr-flows will be rejected.');
	}
	router.use(createAuthorize({ database, allowedRoles, logger }));

	router.post('/pages/:id', requireUuidParam('id'), async (req, res, next) => {
		try {
			const id = req.params.id;
			const response = await runPages(id);
			res.json(response);
		}
		catch (error) {
			logger.error('Error in /pages', { error: error.message });
			next(error);
		}
	});

	router.post('/files/:fileUuid', requireUuidParam('fileUuid'), async (req, res, next) => {
		try {
			const fileUuid = req.params.fileUuid;
			const response = await runFiles(fileUuid);
			res.json(response);
		} catch (error) {
			logger.error('Error in /files', { error: error.message });
			next(error);
		}
	});

	// Server-side upstream item read/create. The upstream (admin-capable) token
	// is used here via process.env (UpstreamAuthToken) and is no longer handed to
	// the Flows $env sandbox. Callers are the Publish flows, authenticating with
	// Bearer {{$env.FLOWS_LOCAL_TOKEN}} (gated by the authorize middleware above).
	const rejectCollection = (collection, res) =>
		res.status(400).json({
			errors: [{ message: `Collection not allowed: ${collection}`, extensions: { code: 'INVALID_PAYLOAD' } }]
		});

	router.get('/upstream/items/:collection/:item', async (req, res, next) => {
		try {
			const { collection, item } = req.params;
			if (!isAllowedCollection(collection)) return rejectCollection(collection, res);
			const data = await getUpstreamItem(collection, item);
			res.json({ data });
		} catch (error) {
			logger.error('Error in GET /upstream/items', { error: error.message });
			next(error);
		}
	});

	router.post('/upstream/items/:collection', async (req, res, next) => {
		try {
			const { collection } = req.params;
			if (!isAllowedCollection(collection)) return rejectCollection(collection, res);
			const data = await createUpstreamItem(collection, req.body);
			res.json({ data });
		} catch (error) {
			logger.error('Error in POST /upstream/items', { error: error.message });
			next(error);
		}
	});

	router.use((err, req, res, next) => {
		res.status(500).json({
		  status: 'error',
		  message: err.message
		});
	});

};
