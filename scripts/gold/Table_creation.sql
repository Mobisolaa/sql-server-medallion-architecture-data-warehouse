/* =================================================================================================================================================
Customer Table;
--Join tables holding customer info together.2 gender columns show up in 2 tables,agreed that cst_gender from the crm_cust_info should take precedence.
--Rename columns to meaningful names. Naming convention is to use snake case; lower case with underscores to seperate words
--Create Surrogate key as the unique identifier
--All objects in the Gold layer will be created as a virtual one 
==================================================================================================================================================*/
IF OBJECT_ID('gold.dim_customers', 'V') IS NOT NULL
    DROP VIEW gold.dim_customers;
GO

CREATE VIEW gold.dim_customers AS

SELECT 
       ROW_NUMBER() OVER (ORDER BY cst_id) AS customer_key, --create a surrogate key, so as not to rely on source data
       ci.cst_id AS customer_id,
       ci.cst_key AS customer_number,
       ci.cst_firstname AS first_name,
       ci.cst_lastname AS last_name,
       lo.cntry AS country,
       ci.cst_marital_status AS marital_status,
       CASE WHEN ci.cst_gndr <> 'n/a' THEN ci.cst_gndr -- CRM is the master repository for gender information.
            ELSE COALESCE(ca.gen,'n/a')
        END AS gender,
       ca.bdate AS birthdate,
       ci.cst_create_date AS creation_date
FROM silver.crm_cust_info ci
LEFT JOIN silver.erp_cust_az12 ca
ON ci.cst_key = ca. cid
LEFT JOIN silver.erp_loc_a101 lo
ON ci.cst_key = lo.cid;

GO

/* =================================================================================================================================================
Products Table;
--Join tables holding products info together.
--Only current products will be analysed. All historical data i.e thos with a product end date will be removed
--Create Surrogate key as the unique identifier
--All objects in the Gold layer will be created as a virtual one 
==================================================================================================================================================*/

IF OBJECT_ID('gold.dim_products','V') IS NOT NULL
    DROP VIEW gold.dim_products
GO

CREATE VIEW gold.dim_products AS
SELECT 
       ROW_NUMBER() OVER ( ORDER BY pd.prd_start_dt, prd_key) AS product_key,
       pd.prd_id AS product_id,
       pd.prd_key AS product_number,
       pd.prd_nm AS product_name,
       pd.cat_id AS category_id,
       pc.cat AS category,
       pc.subcat AS subcategory,
       pc.maintenance,
       pd.prd_cost AS cost,
       pd.prd_line AS product_line,
       pd.prd_start_dt AS start_date
  FROM silver.crm_prd_info pd
  LEFT JOIN silver.erp_px_cat_g1v2 pc
  ON pd.cat_id = pc.id
  WHERE prd_end_dt IS NULL --Retain only products without an end date

  GO


  /* =================================================================================================================================================
Sales Table;
--Bring in the surrogate keys from the dimension tables to easily connect the facts with the dimension tables
--Remove the sls_prd_key originating from the source sytem, since a surrogate key (pr.product_key) has been created from the dimension as the unique identifier
--Remove the sls_cust_id as well. Surrogate key cu.customer_key will serve as the identifier 
--All objects in the Gold layer will be created as a virtual one 
==================================================================================================================================================*/

IF OBJECT_ID('gold.fact_sales','V') IS NOT NULL
    DROP VIEW gold.fact_sales
GO

CREATE VIEW gold.fact_sales AS
SELECT   sd.sls_ord_num AS order_number,
         pr.product_key, --bring in the surrogate key from the products table
         cu.customer_key, --bring in the surrogate key from the customer table
         sd.sls_order_dt AS order_date,
         sd.sls_ship_dt AS shipping_date,
         sd.sls_due_dt AS due_date,
         sd.sls_sales AS sales_amount,
         sd.sls_quantity AS quantity,
         sd.sls_price AS price
  FROM silver.crm_sales_details sd
  LEFT JOIN gold.dim_products pr
  ON sd.sls_prd_key = pr.product_number
  LEFT JOIN gold.dim_customers cu
  ON sd.sls_cust_id=cu.customer_id

  GO

/* =================================================================================================================================================
Fact check the the Gold layer. Confirm that all dimension tables successfully joined to the fact table 
==================================================================================================================================================*/

SELECT * FROM gold.fact_sales f
LEFT JOIN gold.dim_customers c
ON f.customer_key = c.customer_key
LEFT JOIN gold.dim_products p
ON f.product_key = p.product_key
WHERE p.product_key IS NULL
