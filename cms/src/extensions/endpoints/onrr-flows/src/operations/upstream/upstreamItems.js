import { createDirectus, rest, staticToken, readItem, createItem } from '@directus/sdk';
import { UpstreamAuthToken, Endpoints } from '../../constants';
import { logger } from '../../utils';

// Generic upstream item read/create, performed server-side.
//
// The Publish flows used to call the upstream REST API directly with
// Bearer {{$env.CMS_TOKEN}}. That forced the admin-capable upstream token into
// FLOWS_ENV_ALLOW_LIST, which is the SAME gate that exposes `data.$env` to Flow
// exec (run-script) operations -- so any developer-authored exec op could read
// the production bearer. The token now stays here in process.env
// (UpstreamAuthToken, via constants.js), out of reach of the Flows $env sandbox.
//
// The upstream token is admin-capable, so this passthrough must never be used to
// reach Directus system collections (users, roles, permissions, sessions,
// settings, ...). Content collections publish through here; any `directus_*`
// system collection is always rejected.
export function isAllowedCollection(collection) {
    return typeof collection === 'string'
        && collection.length > 0
        && !collection.startsWith('directus_');
}

function upstreamClient() {
    return createDirectus(Endpoints.UPSTREAM_CMS)
        .with(staticToken(UpstreamAuthToken))
        .with(rest());
}

export async function getUpstreamItem(collection, item) {
    try {
        const client = upstreamClient();
        return await client.request(readItem(collection, item));
    } catch (error) {
        logger.error('Error in getUpstreamItem:', error);
        throw new Error('Error in getUpstreamItem');
    }
}

export async function createUpstreamItem(collection, item) {
    try {
        const client = upstreamClient();
        return await client.request(createItem(collection, item));
    } catch (error) {
        logger.error('Error in createUpstreamItem:', error);
        throw new Error('Error in createUpstreamItem');
    }
}
