/** Zoho AU data centre endpoints (Lens of Brown). Change here, not call sites. */
export const ZOHO_REGION = {
	/** Human label for docs / probe output. */
	id: 'com.au' as const,
	accountsBase: 'https://accounts.zoho.com.au',
	crmApiBase: 'https://www.zohoapis.com.au',
	mailApiBase: 'https://mail.zoho.com.au'
};

export const ZOHO_CRM_API_VERSION = 'v8';

export const ZOHO_PASS_PATHS = {
	clientId: 'api_keys/lensofbrown/zoho/client_id',
	clientSecret: 'api_keys/lensofbrown/zoho/client_secret',
	refreshToken: 'api_keys/lensofbrown/zoho/refresh_token'
} as const;

/** Access-token cache file name under XDG cache `zoho/` (dir 0700, file 0600). */
export const ZOHO_TOKEN_CACHE_NAME = 'zoho-access-token.json';
